import SwiftUI

enum Phase: Equatable {
    case idle
    case listening
    case thinking
    case acting(String)
    case asking(String)
    case confirming(String)
    case paused            // human took over
    case error(String)
}

struct Annotation: Identifiable, Equatable {
    enum Kind: String { case circle, rect, arrow, underline, dot }
    let id = UUID()
    var kind: Kind
    var rect: CGRect          // global CG points (top-left origin)
    var arrowFrom: CGPoint?   // for arrows
    var label: String?
    var color: Color
}

struct ClickRipple: Identifiable, Equatable {
    let id = UUID()
    var at: CGPoint           // global CG points
}

struct FloatingText: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var at: CGPoint?          // global CG points; nil = under the bar
    var size: CGFloat = 14
}

/// Single source of truth for one assistant session, observed by the bar and overlay.
@MainActor
final class Session: ObservableObject {
    static let shared = Session()

    @Published var isOpen = false
    @Published var phase: Phase = .idle
    @Published var ripples: [ClickRipple] = []
    @Published var input = ""
    @Published var reply: String?                   // latest on-screen text reply
    @Published var replySize: CGFloat = 14
    @Published var transcript: [String] = []        // short log of what it did
    @Published var annotations: [Annotation] = []
    @Published var floatingTexts: [FloatingText] = []
    @Published var confirmRemaining: Double = 0
    @Published var micOn = false
    @Published var startedEarly = false             // Claude has a head start, but the user may still be talking
    @Published var hoveredOverlayItem: UUID?        // annotation/floating text showing its × button

    private var askContinuation: CheckedContinuation<String, Never>?
    private var confirmContinuation: CheckedContinuation<Bool, Never>?
    private var confirmTask: Task<Void, Never>?

    var statusLabel: String {
        switch phase {
        case .idle: startedEarly ? "Thinking" : micOn ? "Listening" : "Ready"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .acting(let what): what
        case .asking: "Waiting for you"
        case .confirming: "Review before I continue"
        case .paused: "You're in control"
        case .error: "Something went wrong"
        }
    }

    var isWorking: Bool {
        switch phase { case .thinking, .acting, .confirming, .paused: true; default: false }
    }

    // MARK: User actions

    func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input = ""
        submit(text)
    }

    func submit(_ text: String) {
        Speaker.shared.stop()
        if isOpen { BarController.shared.releaseFocus() }   // typed or spoken, what follows must reach the user's app
        if let c = askContinuation {
            askContinuation = nil
            phase = .thinking
            c.resume(returning: text)
            return
        }
        reply = nil
        if let quick = quickRoute(text) {
            Agent.shared.cancelEarly()
            return run(quick, text)
        }
        phase = .thinking
        Agent.shared.send(text)
    }

    /// Gives Claude a head start on what the user has probably finished saying.
    func startEarly(_ text: String) {
        guard askContinuation == nil, !isWorking, quickRoute(text) == nil, !Voice.isStopCommand(text) else { return }
        Agent.shared.startEarly(text)
    }

    /// What to do at once for this text, or nil if it needs Claude (or answers a question Claude asked).
    func quickRoute(_ text: String) -> QuickRoute? {
        guard askContinuation == nil, !isWorking else { return nil }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        return QuickRoute.parse(text, inBrowser: Browser(rawValue: front) != nil, lastScroll: recentScroll, appNamed: AppControl.installedName)
    }

    /// For "again" and "a little more", which only make sense just after a scroll.
    private var lastScroll: (pixels: Int, at: Date)?
    private var recentScroll: Int? { lastScroll.flatMap { Date().timeIntervalSince($0.at) < 15 ? $0.pixels : nil } }

    private func run(_ quick: QuickRoute, _ text: String) {
        phase = .acting(quick.label)
        if case .scroll(let pixels) = quick { lastScroll = (pixels, Date()) } else { lastScroll = nil }
        Task {
            do {
                reply = try await quick.run()
                log("You: \(text)")
                Agent.record("User: \(text)")
                Agent.record("Aurafall: \(reply ?? "")")
                Agent.shared.note("\"\(text)\" → \(reply ?? "")")
                if quick.isSpoken { Speaker.shared.say(reply) }
            } catch ToolError.failed(let why) where quick.claudeCanRetry {
                guard case .acting = phase else { return }   // stopped meanwhile
                Agent.shared.note("tried a shortcut for the next request, but: \(why)")
                phase = .thinking
                Agent.shared.send(text)
                return
            } catch {
                reply = (error as? ToolError)?.message ?? error.localizedDescription
                Speaker.shared.say(reply)
            }
            if case .acting = phase { phase = .idle }
        }
    }

    /// Stops everything immediately: agent, pending prompts, overlays.
    func stop() {
        if isWorking { AgentJobs.shared.cancelAll() }   // stopping mid-task means everything; just closing the bar doesn't
        Agent.shared.stop()
        Voice.shared.stop()
        Speaker.shared.stop()
        resolveConfirm(false)
        if let c = askContinuation { askContinuation = nil; c.resume(returning: "[The user stopped the session.]") }
        annotations = []
        floatingTexts = []
        phase = .idle
        isOpen = false
        BarController.shared.hide()
    }

    // MARK: Agent-driven prompts

    func ask(_ question: String) async -> String {
        reply = question
        phase = .asking(question)
        Speaker.shared.say(question)
        BarController.shared.focusInput()
        return await withCheckedContinuation { askContinuation = $0 }
    }

    /// Shows a countdown; resolves true when it elapses or the user taps Continue, false on Cancel.
    func confirm(_ description: String, seconds: Double) async -> Bool {
        phase = .confirming(description)
        confirmRemaining = seconds
        Hotkey.shared.setTabCaptured(true)
        confirmTask?.cancel()
        confirmTask = Task { [weak self] in
            while let self, self.confirmRemaining > 0 {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
                self.confirmRemaining = max(0, self.confirmRemaining - 0.1)
            }
            self?.resolveConfirm(true)
        }
        return await withCheckedContinuation { confirmContinuation = $0 }
    }

    func resolveConfirm(_ approved: Bool) {
        confirmTask?.cancel()
        Hotkey.shared.setTabCaptured(false)
        guard let c = confirmContinuation else { return }
        confirmContinuation = nil
        phase = approved ? .acting("Continuing") : .thinking
        c.resume(returning: approved)
    }

    func removeOverlayItem(_ id: UUID) {
        annotations.removeAll { $0.id == id }
        floatingTexts.removeAll { $0.id == id }
        hoveredOverlayItem = nil
    }

    func log(_ line: String) {
        transcript = Array((transcript + [line]).suffix(50))
    }
}

extension String {
    /// Strips markdown so replies render as plain text (headings, bullets, emphasis, code, links).
    var plainText: String {
        var s = self
        for (pattern, template) in [
            (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),                 // [text](url) → text
            (#"(?m)^\s{0,3}(#{1,6}|>|[-*+]|\d+[.)])\s+"#, ""),  // headings, quotes, bullets, numbers
            (#"(\*\*|__|\*|`+|~~)"#, ""),                       // emphasis and code marks
        ] {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
