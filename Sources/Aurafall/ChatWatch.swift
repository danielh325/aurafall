import AppKit
import ApplicationServices
import Foundation
import os

enum ChatSurface: String, Codable, CaseIterable {
    case chatGPTDesktop = "chatgpt-desktop", claudeDesktop = "claude-desktop", harness = "harness-desktop"

    var name: String {
        switch self {
        case .chatGPTDesktop: return "ChatGPT"
        case .claudeDesktop: return "Claude"
        case .harness: return "DeepSeek Harness"
        }
    }

    /// Harness is only an app, so its name says it all.
    var place: AgentAlert.Place? { self == .harness ? nil : .desktop }

    var bundleIDs: Set<String> {
        switch self {
        case .chatGPTDesktop: return ["com.openai.chat", "com.openai.codex"]
        case .claudeDesktop: return ["com.anthropic.claudefordesktop"]
        case .harness: return ["com.deepseek.dsh"]
        }
    }
}

/// A quiet window alone is insufficient. Require a generation signal followed by the controls of a new response.
struct ChatProgress {
    enum Result: Equatable { case pending, needsInput(AgentAlert.Attention), finished, unconfirmed }
    struct Sample: Equatable {
        var conversation: String
        var generating: Bool
        var responseControls: Int
        /// The user's messages in the window, oldest first.
        var turns: [Turn] = []
        var attention: AgentAlert.Attention? = nil
    }
    struct Turn: Equatable {
        /// What was said, as a hash that is only good while Jarvis runs.
        let said: Int
        /// Its answer shows the controls that only a complete answer has.
        var answered = false
        var replyQuestion = false
    }

    /// Nothing was sent, or this app's stop button isn't recognised.
    static let startLimit: Duration = .seconds(180)
    /// It stopped without a finished response: stopped by hand, an error, or waiting for an answer.
    static let quietLimit: Duration = .seconds(20)

    /// The user opened another chat in the window and never came back.
    static let elsewhereLimit: Duration = .seconds(10 * 60)

    /// Response controls that show the new answer is complete.
    private var needed: Int
    private var conversation: String
    private var isNewChat: Bool
    private(set) var sawGeneration = false
    private var quietSamples = 0
    private var quietSince: Duration?
    private var elsewhereSince: Duration?
    /// Another chat is open in the window.
    var isElsewhere: Bool { elsewhereSince != nil }
    private let baseline: Sample
    /// The message being followed. Chats get new titles at any time, but what was said stays.
    private var followed: Int?
    private var announced: AgentAlert.Attention?
    private(set) var completedWithQuestion = false

    init(baseline: Sample) {
        self.baseline = baseline
        conversation = baseline.conversation
        isNewChat = baseline.responseControls == 0
        needed = baseline.responseControls + Self.newControls(baseline)
    }

    /// Claude Code also puts a copy button on the message the user sent.
    private static func newControls(_ sample: Sample) -> Int { sample.conversation.hasSuffix("Claude Code") ? 2 : 1 }

    mutating func check(_ sample: Sample, at time: Duration) -> Result {
        if followed == nil, sample.generating || sample.attention != nil && baseline.attention == nil, let last = sample.turns.last,
           sample.turns.count > baseline.turns.count || last.said != baseline.turns.last?.said {
            followed = last.said
        }
        if let followed { return follow(followed, in: sample, at: time) }
        // This app labels messages, so wait for the sent one to show up.
        if !sample.turns.isEmpty || !baseline.turns.isEmpty { return time > Self.startLimit ? .unconfirmed : .pending }
        return checkTitle(sample, at: time)
    }

    private mutating func follow(_ said: Int, in sample: Sample, at time: Duration) -> Result {
        sawGeneration = true
        guard let index = sample.turns.lastIndex(where: { $0.said == said }) else {
            // Another chat says nothing about this answer. Wait for the user to come back.
            quietSamples = 0
            quietSince = nil
            let since = elsewhereSince ?? time
            elsewhereSince = since
            return time - since > Self.elsewhereLimit ? .unconfirmed : .pending
        }
        elsewhereSince = nil
        // A later message of the user's can be under way already.
        if index == sample.turns.count - 1, let attention = sample.attention { return pause(for: attention) }
        if sample.generating, index == sample.turns.count - 1 {
            resume()
            return .pending
        }
        quietSamples = sample.turns[index].answered ? quietSamples + 1 : 0
        if quietSamples >= 2 {
            completedWithQuestion = announced != .question && sample.turns[index].replyQuestion
            return .finished
        }
        let since = quietSince ?? time
        quietSince = since
        return time - since > Self.quietLimit ? .unconfirmed : .pending
    }

    /// For apps that don't label who said what.
    private mutating func checkTitle(_ sample: Sample, at time: Duration) -> Result {
        if sample.conversation != conversation {
            if !sawGeneration {
                // The message may be sent in a chat that was opened after tracking began.
                isNewChat = sample.responseControls <= 1
                needed = sample.responseControls + (sample.generating ? 1 : Self.newControls(sample))
            } else if !isNewChat || sample.responseControls > (sample.generating ? 4 : 2) {
                // Another chat says nothing about this answer. Wait for the user to come back.
                quietSamples = 0
                quietSince = nil
                let since = elsewhereSince ?? time
                elsewhereSince = since
                return time - since > Self.elsewhereLimit ? .unconfirmed : .pending
            }
            // A new chat gets its title in several steps while its first answer is written.
            conversation = sample.conversation
        }
        elsewhereSince = nil
        if let attention = sample.attention, sawGeneration || baseline.attention == nil {
            sawGeneration = true
            return pause(for: attention)
        }
        if sample.generating {
            sawGeneration = true
            resume()
            return .pending
        }
        guard sawGeneration else { return time > Self.startLimit ? .unconfirmed : .pending }
        if sample.responseControls >= needed {
            quietSamples += 1
            if quietSamples >= 2 { return .finished }
        } else {
            quietSamples = 0
        }
        let since = quietSince ?? time
        quietSince = since
        return time - since > Self.quietLimit ? .unconfirmed : .pending
    }

    private mutating func pause(for attention: AgentAlert.Attention) -> Result {
        quietSamples = 0
        quietSince = nil
        guard announced != attention else { return .pending }
        announced = attention
        return .needsInput(attention)
    }

    private mutating func resume() {
        announced = nil
        quietSamples = 0
        quietSince = nil
    }
}

/// What the buttons of a chat window say about its answer.
enum ChatButtons {
    static func meansGenerating(_ label: String) -> Bool {
        let text = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return exact.contains(text) || starts.contains(where: text.hasPrefix)
    }

    static func endsResponse(_ label: String) -> Bool {
        responses.contains(label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func startsUserMessage(_ heading: String) -> Bool { has(heading, ["you said", "你说", "您说"]) }
    static func startsAnswer(_ heading: String) -> Bool {
        has(heading, ["claude responded", "chatgpt said", "claude said", "claude 回复", "claude 回答", "claude回复", "chatgpt 说", "chatgpt说"])
    }
    private static func has(_ text: String, _ starts: [String]) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return starts.contains(where: text.hasPrefix)
    }

    // Whole labels, because "Stop sharing" or "Stop speaking" say nothing about the answer.
    private static let exact: Set<String> = ["stop", "interrupt", "stop-button", "stop claude", "stop chatgpt", "stop codex", "停止", "中断"]
    private static let starts = ["stop generat", "stop respon", "stop stream", "stop answer", "stop turn", "interrupt turn",
                                 "停止生成", "停止回复", "停止回答", "中止生成", "终止生成"]
    // ChatGPT's "Copy message" is on the user's own messages.
    private static let responses: Set<String> = ["copy", "copy response", "复制", "复制回复", "复制回答"]
}

/// Reads the original accessibility window without changing the active app, tab, or Space.
struct DesktopChatWindow: @unchecked Sendable {
    let element: AXUIElement

    private static let names = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXChildrenAttribute, kAXValueAttribute]

    /// nil when the window is gone or couldn't be read whole, as part of a tree can hide the stop button.
    nonisolated func sample(surface: ChatSurface? = nil) -> ChatProgress.Sample? {
        let end = ContinuousClock.now.advanced(by: .seconds(2))
        let readSidebar = surface == .claudeDesktop || surface == .harness
        let names = Self.names + (readSidebar ? ["AXURL", "AXDOMClassList"] : [])
        var controls = 0, generating = false, document: String?, windowTitle: String?
        var pending = [(element, 0)], visits = 0, parts: [WindowPart] = []
        var turns: [ChatProgress.Turn] = [], inAnswer = false, awaitingText = false
        var answerEnding = ""
        while let (item, depth) = pending.popLast() {
            guard visits < 6000, ContinuousClock.now < end else { return nil }
            visits += 1
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(item, names as CFArray, [], &values) == .success,
                  let got = values as? [CFTypeRef], got.count == names.count else {
                if visits == 1 { return nil }
                continue   // elements come and go while an answer is being written
            }
            let role = got[0] as? String
            if readSidebar {
                parts.append(WindowPart(role: role ?? "", depth: depth, label: Self.words(got[1]) ?? Self.words(got[2]) ?? "",
                                        value: Self.words(got[5]) ?? "", url: got[6] as? URL,
                                        classes: (got[7] as? [String])?.joined(separator: " ") ?? ""))
            }
            if visits == 1 { windowTitle = got[1] as? String }
            if role == "AXWebArea", document == nil {
                document = got[1] as? String
            }
            if role == kAXButtonRole {
                let labels = got[1...3].compactMap { $0 as? String }
                if labels.contains(where: ChatButtons.meansGenerating) { generating = true }
                if labels.contains(where: ChatButtons.endsResponse) {
                    controls += 1
                    if inAnswer, !turns.isEmpty {
                        turns[turns.count - 1].answered = true
                        turns[turns.count - 1].replyQuestion = AgentAlert.Attention.inReply(answerEnding) != nil
                        inAnswer = false
                    }
                }
            }
            if role == "AXHeading" {
                let heading = Self.words(got[1]) ?? Self.words(got[2]) ?? Self.text(in: item)
                if ChatButtons.startsUserMessage(heading) {
                    turns.append(.init(said: heading.hashValue))
                    inAnswer = false
                    awaitingText = true
                    continue   // its own words are read already
                }
                if ChatButtons.startsAnswer(heading) { inAnswer = true; awaitingText = false; answerEnding = "" }
            }
            // ChatGPT's heading only says who; the message follows.
            if awaitingText, role == kAXStaticTextRole, let said = Self.words(got[5]) {
                turns[turns.count - 1] = .init(said: said.hashValue)
                awaitingText = false
            }
            if inAnswer, role == kAXStaticTextRole, let words = Self.words(got[5]) {
                answerEnding = String((answerEnding + " " + words).suffix(500))
            }
            if let children = got[4] as? [AXUIElement] { pending += children.reversed().map { ($0, depth + 1) } }
        }
        guard let conversation = document ?? windowTitle else { return nil }
        return .init(conversation: conversation, generating: generating, responseControls: controls, turns: turns,
                     attention: surface.flatMap { Self.attention(in: $0, windowTitle: windowTitle ?? "", parts: parts) })
    }

    private nonisolated static func attention(in surface: ChatSurface, windowTitle: String, parts: [WindowPart]) -> AgentAlert.Attention? {
        guard !parts.isEmpty else { return nil }
        let chats = surface == .claudeDesktop ? ChatSidebar.claude(parts) : ChatSidebar.harness(parts)
        let view = OpenView(app: surface.bundleIDs.first!, window: windowTitle, parts: parts)
        guard let chat = chats?.first(where: view.shows), case .needsInput(let attention) = chat.state else { return nil }
        return attention
    }

    private nonisolated static func words(_ value: CFTypeRef?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// A heading's name can be in the pieces of text below it.
    private nonisolated static func text(in heading: AXUIElement) -> String {
        var pending = [heading], found: [String] = [], visits = 0
        while let item = pending.popLast(), visits < 30 {
            visits += 1
            var value: CFTypeRef?, children: CFTypeRef?
            AXUIElementCopyAttributeValue(item, kAXValueAttribute as CFString, &value)
            if let words = words(value) { found.append(words); continue }
            AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &children)
            pending += ((children as? [AXUIElement]) ?? []).reversed()
        }
        return found.joined(separator: " ")
    }
}

@MainActor
final class ChatWatch {
    static let shared = ChatWatch()
    private static let log = Logger(subsystem: "local.jarvis.app", category: "chat-watch")
    private static let limit: Duration = .seconds(45 * 60)
    private struct Tracking { let id: UUID; let task: Task<Void, Never>; let what: AgentAlert.Ongoing; var answering = false, chat = "" }
    private var tracking: [ChatSurface: Tracking] = [:]

    /// A message is about to be sent, or its answer isn't finished.
    var isTracking: Bool { !tracking.isEmpty }
    var ongoing: [AgentAlert.Ongoing] { tracking.values.filter(\.answering).map(\.what) }
    /// The window title of the chat whose answer is being followed in this app.
    func followed(in surface: ChatSurface) -> String? { tracking[surface].flatMap { $0.answering ? $0.chat : nil } }

    /// Whether the open chat of this app is a new one: nobody has said anything in it. False also if that can't be told.
    func isNewChat(in app: NSRunningApplication) async -> Bool {
        guard ChatSurface.allCases.contains(where: { $0.bundleIDs.contains(app.bundleIdentifier ?? "") }),
              let window = AX.element(AX.app(app.processIdentifier, timeout: AX.messagingTimeout), kAXFocusedWindowAttribute) else { return false }
        AXUIElementSetMessagingTimeout(window, 0.5)
        let target = DesktopChatWindow(element: window)
        guard let seen = await Task.detached(priority: .utility, operation: { target.sample() }).value else { return false }
        return seen.turns.isEmpty && seen.responseControls == 0 && !seen.generating
    }

    enum Start: Equatable { case fresh, keepCurrent, refuse(String) }

    /// Sending can take more than one try, and each try asks for tracking again.
    /// - Parameter answering: whether the message tracked now is being answered; nil when none is.
    static func start(over answering: Bool?, seeing sample: ChatProgress.Sample?) -> Start {
        if answering == true {
            return .refuse("Jarvis is already tracking an earlier reply in this app. Send the message anyway, and tell the user this one won't be announced.")
        }
        // The first try may have gone through after all; its tracking is still waiting for just that.
        if answering == false, sample?.generating ?? true { return .keepCurrent }
        guard let sample else { return .refuse("Jarvis couldn't read this chat window. Send the message anyway, and tell the user this one won't be announced.") }
        return sample.generating ? .refuse("This chat is still answering something else, so Jarvis can't track a new message in it yet.") : .fresh
    }

    /// Developer check: `--check-chat <surface>` prints what the tracker sees in that app, without titles or text.
    static func checkIfAsked() {
        let arguments = CommandLine.arguments
        guard let i = arguments.firstIndex(of: "--check-chat"), i + 1 < arguments.count, let surface = ChatSurface(rawValue: arguments[i + 1]) else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.runningApplications.first(where: { surface.bundleIDs.contains($0.bundleIdentifier ?? "") }),
              let window = AX.element(AX.app(app.processIdentifier), kAXMainWindowAttribute) ?? AX.element(AX.app(app.processIdentifier), kAXFocusedWindowAttribute) else {
            print("no access or no window"); exit(1)
        }
        AXUIElementSetMessagingTimeout(window, 0.5)
        let target = DesktopChatWindow(element: window), started = ContinuousClock.now
        var progress: ChatProgress?, last: ChatProgress.Sample?
        while started.duration(to: .now) < .seconds(90) {
            let before = ContinuousClock.now
            let sample = target.sample()
            let took = before.duration(to: .now), time = started.duration(to: .now)
            guard let sample else { print(time, "unreadable", took); usleep(400_000); continue }
            if progress == nil { progress = ChatProgress(baseline: sample) }
            let result = progress!.check(sample, at: time)
            if sample != last || result != .pending {
                print(time, "answering", sample.generating, "copy", sample.responseControls, "answered", sample.turns.map(\.answered),
                      "same title", sample.conversation == last?.conversation, "read in", took, result)
            }
            last = sample
            if result != .pending { exit(0) }
            usleep(400_000)
        }
        exit(0)
    }

    func arm(_ surface: ChatSurface, title: String, phone: UUID?, language: Language) async throws {
        try AX.ensureTrusted()
        guard let front = NSWorkspace.shared.frontmostApplication, let bundle = front.bundleIdentifier,
              surface.bundleIDs.contains(bundle),
              let focused = AX.element(AX.app(front.processIdentifier, timeout: AX.messagingTimeout), kAXFocusedWindowAttribute) else {
            throw ToolError.failed("Open the intended desktop conversation before arming its tracker.")
        }
        // Chromium apps describe their page only once asked to.
        AXUIElementSetAttributeValue(AX.app(front.processIdentifier, timeout: AX.messagingTimeout), "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetMessagingTimeout(focused, 0.5)
        let target = DesktopChatWindow(element: focused)
        let seen = await Task.detached(priority: .utility, operation: { target.sample(surface: surface) }).value
        switch Self.start(over: tracking[surface]?.answering, seeing: seen) {
        case .refuse(let why): throw ToolError.failed(why)
        case .keepCurrent: return
        case .fresh: break
        }
        guard let baseline = seen else { return }
        tracking[surface]?.task.cancel()
        let started = ContinuousClock.now, id = UUID()
        let task = Task {
            defer { if tracking[surface]?.id == id { tracking[surface] = nil } }   // a newer try may have taken over
            var progress = ChatProgress(baseline: baseline)
            var lastRead = started
            while !Task.isCancelled, started.duration(to: .now) < Self.limit {
                // Short answers come and go quickly, so look often until one begins.
                try? await Task.sleep(for: progress.sawGeneration ? .seconds(1.5) : .milliseconds(400))
                guard !Task.isCancelled else { return }
                guard let sample = await Task.detached(priority: .utility, operation: { target.sample(surface: surface) }).value, !Task.isCancelled else {
                    if lastRead.duration(to: .now) > .seconds(60) { break }   // the window was closed
                    continue
                }
                lastRead = .now
                let next = progress.check(sample, at: started.duration(to: .now))
                if progress.sawGeneration, tracking[surface]?.id == id {
                    if tracking[surface]?.answering == false || sample.generating && !progress.isElsewhere { tracking[surface]?.chat = sample.conversation }
                    tracking[surface]?.answering = true
                }
                if case .needsInput(let attention) = next {
                    report(surface, title: title, phone: phone, language: language, outcome: .needsInput(attention))
                    continue
                }
                if next != .pending {
                    // Never the chat's title or text.
                    Self.log.notice("\(surface.rawValue, privacy: .public): \(String(describing: next), privacy: .public), saw it answering: \(progress.sawGeneration), reply controls \(baseline.responseControls) then \(sample.responseControls)")
                    let outcome: AgentAlert.Outcome = next == .finished
                        ? (progress.completedWithQuestion ? .needsInput(.question) : .finished) : .unconfirmed
                    report(surface, title: title, phone: phone, language: language, outcome: outcome)
                    return
                }
            }
            if !Task.isCancelled { report(surface, title: title, phone: phone, language: language, outcome: .unconfirmed) }
        }
        tracking[surface] = Tracking(id: id, task: task, what: .init(agent: surface.name, place: surface.place, title: title, phone: phone))
    }

    private func report(_ surface: ChatSurface, title: String, phone: UUID?, language: Language,
                        outcome: AgentAlert.Outcome) {
        let alert = AgentAlert(agent: surface.name, place: surface.place, title: title, language: language, outcome: outcome)
        AgentJobs.shared.queue(alert, for: phone)
    }
}
