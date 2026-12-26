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
    private(set) var confirmLimit: Double = 0, confirmNeedsYes = false, confirmID: UUID?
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

    /// `phone` asked for it, so that is where the answer goes; nil is the user at the Mac.
    func submit(_ text: String, from phone: UUID? = nil) {
        if confirmNeedsYes, PhoneLink.shared.settlesConfirm(text) { return }   // said at the Mac, about what a phone asked for
        PhoneLink.shared.origin = phone
        if obeyStop(text) { return }
        if Voice.isGoodbye(text) { return leave() }
        Speaker.shared.stop()
        ComputerControl.shared.requestWasSent()
        if isOpen { BarController.shared.releaseFocus() }   // typed or spoken, what follows must reach the user's app
        if let c = askContinuation {
            askContinuation = nil
            phase = .thinking
            c.resume(returning: text)
            return
        }
        reply = nil
        if Self.isComplaint(text), let last = lastRoutine, Date().timeIntervalSince(last.at) < 60 { Routine.forget(last.request) }
        lastRoutine = nil
        if let quick = quickRoutes(text) {
            Agent.shared.cancelEarly()
            Agent.shared.dropCheck()
            return run(quick, text)
        }
        if let routine = Routine.find(text), !isWorking {
            Agent.shared.cancelEarly()
            Agent.shared.dropCheck()
            return run(routine, text)
        }
        phase = .thinking
        Agent.shared.send(text)
    }

    /// Nothing is under way and Claude isn't waiting for an answer, so what the user says is a new request.
    var isFree: Bool { askContinuation == nil && !isWorking }

    /// Gives Claude a head start on what the user has probably finished saying.
    func startEarly(_ text: String) {
        guard isFree, !isInstant(text) else { return }
        Agent.shared.startEarly(text)
    }

    /// What to do at once for this text, or nil if it needs Claude (or answers a question Claude asked).
    func quickRoutes(_ text: String) -> [QuickRoute]? {
        guard isFree else { return nil }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        return QuickRoute.chain(text, inBrowser: Browser(rawValue: front) != nil, lastScroll: recentScroll, appNamed: AppControl.installedName)
    }

    /// Whether this can be done without Claude.
    func isInstant(_ text: String) -> Bool { asksToStop(text) || Voice.isGoodbye(text) || quickRoutes(text) != nil || (isFree && Routine.find(text) != nil) }

    private var lastRoutine: (request: String, at: Date)?
    static func isComplaint(_ text: String) -> Bool {
        text.range(of: #"^\W*(?:no|nope|wrong|not|undo|that'?s\s+(?:not|wrong)|that\s+(?:is\s+(?:not|wrong)|didn'?t))\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Does again what Claude did for the same words before. If a step fails, Claude takes over.
    private func run(_ routine: Routine, _ text: String) {
        phase = .acting("Working")
        let agent = Agent.shared
        agent.openFirstApp(of: text)
        let turn = agent.turn
        Task {
            let steps = StepRun()
            await Tools.$turn.withValue(turn) {
                steps.add(routine.steps)
                await steps.finish()
            }
            guard turn == agent.turn else { return }   // stopped meanwhile
            if steps.failed {
                Routine.forget(text)
                agent.note("ran the usual steps for the next request, but one failed:\n\(steps.log.joined(separator: "\n"))")
                phase = .thinking
                agent.send(text)
                return
            }
            lastRoutine = (text, Date())
            finish(text, routine.say)
            phase = .idle
        }
    }

    /// Shows, speaks and remembers the outcome of something done without Claude.
    private func finish(_ text: String, _ outcome: String, spoken: Bool = true) {
        reply = outcome
        log("You: \(text)")
        Agent.record("User: \(text)")
        Agent.record("Aurafall: \(outcome)")
        Agent.shared.note("\"\(text)\" → \(outcome)")
        if spoken || PhoneLink.shared.origin != nil { Speaker.shared.say(outcome) }   // on the phone nobody sees it happen
    }

    /// For "again" and "a little more", which only make sense just after a scroll.
    private var lastScroll: (pixels: Int, at: Date)?
    private var recentScroll: Int? { lastScroll.flatMap { Date().timeIntervalSince($0.at) < 15 ? $0.pixels : nil } }

    private func run(_ steps: [QuickRoute], _ text: String) {
        if case .scroll(let pixels) = steps.last { lastScroll = (pixels, Date()) } else { lastScroll = nil }
        phase = .acting(steps[0].label)
        Task {
            var done: [String] = []
            do {
                for step in steps {
                    guard case .acting = phase else { return }   // stopped meanwhile
                    phase = .acting(step.label)
                    done.append(try await step.run())
                    if case .openURL = step, step != steps.last { await AppControl.waitUntil(1.5) { Browser.isFront } }
                }
                finish(text, done.joined(separator: " "), spoken: steps.contains(where: \.isSpoken))
            } catch ToolError.failed(let why) where steps[done.count].claudeCanRetry {
                guard case .acting = phase else { return }   // stopped meanwhile
                Agent.shared.note("tried shortcuts for the next request. Done: \(done.isEmpty ? "nothing" : done.joined(separator: " ")) Then: \(why)")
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

    /// Something is under way that "stop" can end, if only a question, a check of the last result or background agents.
    private var isBusy: Bool { !isFree || Agent.shared.isChecking || !AgentJobs.shared.running.isEmpty }

    /// "No, that's wrong. Stop." counts too, but only while there is something to stop.
    func asksToStop(_ text: String) -> Bool {
        let lastSentence = text.split { ".!?".contains($0) }.last.map(String.init) ?? ""
        return Voice.isStopCommand(text) || (isBusy && Voice.isStopCommand(lastSentence))
    }

    /// Never leaves "stop" to Claude, which would take it for the next request.
    private func obeyStop(_ text: String) -> Bool {
        guard asksToStop(text) else { return false }
        Agent.shared.cancelEarly()
        if isBusy { AgentJobs.shared.cancelAll(); stop() } else { Speaker.shared.stop() }
        return true
    }

    /// "Bye" puts the bar away and ends the listening. Work under way carries on, but nothing that still needed the user's word.
    func leave() {
        switch phase {
        case .asking, .confirming: return stop()
        default: break
        }
        Voice.shared.stop()
        Speaker.shared.stop()
        if !isWorking { isOpen = false }   // Esc Esc still stops what is under way
        BarController.shared.hide()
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
        BarController.shared.reveal()
        BarController.shared.focusInput()
        return await withCheckedContinuation { askContinuation = $0 }
    }

    /// Shows a countdown; resolves true when it elapses or the user taps Continue, false on Cancel.
    /// Whoever asked by phone may not be looking, so then it takes a yes, and no answer is a no.
    func confirm(_ description: String, seconds: Double) async -> Bool {
        resolveConfirm(false)   // only one at a time
        let needsYes = PhoneLink.shared.origin != nil, seconds = needsYes ? PhoneLink.confirmSeconds : seconds
        (confirmLimit, confirmNeedsYes, confirmID) = (seconds, needsYes, UUID())
        phase = .confirming(description)
        confirmRemaining = seconds
        if needsYes { Speaker.shared.say("Should I go ahead? \(description)") }
        BarController.shared.reveal()   // it goes ahead by itself, so the user has to see it
        if !needsYes { Hotkey.shared.setTabCaptured(true) }   // two minutes is long enough to press Tab for something else
        confirmTask?.cancel()
        confirmTask = Task { [weak self] in
            while let self, self.confirmRemaining > 0 {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
                self.confirmRemaining = max(0, self.confirmRemaining - 0.1)
            }
            self?.resolveConfirm(!needsYes)
        }
        return await withCheckedContinuation { confirmContinuation = $0 }
    }

    func resolveConfirm(_ approved: Bool) {
        confirmTask?.cancel()
        Hotkey.shared.setTabCaptured(false)
        guard let c = confirmContinuation else { return }
        (confirmContinuation, confirmID) = (nil, nil)
        PhoneLink.shared.questionIsOver()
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
