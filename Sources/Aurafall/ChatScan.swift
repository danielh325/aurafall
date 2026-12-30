import AppKit
import ApplicationServices
import os

/// Follows chats on this Mac, including those the user started, without bringing an app forward.
@MainActor
final class ChatScan {
    static let shared = ChatScan()
    nonisolated static let every: Duration = .seconds(ChatLedger.every)
    /// Without a hand on the Mac for this long, the user may be elsewhere with the phone.
    static let untouched: TimeInterval = 5 * 60
    /// Two records of the same chat end within this time.
    private static let sameWithin: TimeInterval = 90
    private static let log = Logger(subsystem: "local.jarvis.app", category: "chat-scan")

    /// Where to look. Two of them can be about the same app.
    enum Source: String, CaseIterable {
        case orca, claudeCode, codex, claudeWindow, harnessWindow, chatGPTWindow
        var apps: Set<ChatApp> {
            switch self {
            case .orca: [.orca]
            case .claudeCode: [.claude, .terminal]
            case .codex: [.chatGPT, .terminal]
            case .claudeWindow: [.claude]
            case .harnessWindow: [.harness]
            case .chatGPTWindow: [.chatGPT]
            }
        }
    }

    /// The Mac, so tests can play it.
    @MainActor struct Hands {
        var now: () -> Date = { Date() }
        var read: @MainActor (Source) async -> ChatLedger.Reading = { await ChatScan.shared.readers.read($0) }
        var view: @MainActor () async -> OpenView? = { await ChatReaders.view() }
        var isAtMac: @MainActor () -> Bool = { !Away.isUserGone() && !Voice.isScreenLocked() }
        var lastTouch: @MainActor () -> TimeInterval = { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) }
        /// The phone used last, and whether its app is open.
        var phone: @MainActor () -> (id: UUID, isListening: Bool)? = {
            let link = PhoneLink.shared
            guard AppSettings.shared.phoneLink, let last = link.phones.all.max(by: { $0.lastUsed < $1.lastUsed }) else { return nil }
            return (last.id, link.isListening(last.id))
        }
        var isFollowed: @MainActor (SeenChat) -> Bool = { ChatScan.isFollowed($0) }
        var announce: @MainActor (AgentAlert, UUID?) -> Void = { AgentJobs.shared.queue($0, for: $1) }
    }
    var hands = Hands()
    lazy var readers = ChatReaders()

    private var ledgers: [Source: ChatLedger] = [:]
    private var told: [(app: ChatApp, title: String, needsInput: Bool, by: Source, at: Date)] = []
    /// Those that seem to have finished, until the next look. A chat may go on by itself, as with a message that waited in line or a job in the background.
    private var settling: [(ending: ChatLedger.Ending, source: Source)] = []
    private var loop: Task<Void, Never>?
    var recorded: [SeenChat] { ledgers.values.flatMap(\.running) }

    /// As the switches say.
    func applySetting() {
        loop?.cancel()
        loop = nil
        guard AppSettings.shared.watchChats, !AppSettings.shared.watchedChatApps.isEmpty else { (ledgers, settling) = ([:], []); return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.step()
                try? await Task.sleep(for: Self.every)
            }
        }
    }

    func step() async {
        let settings = AppSettings.shared, apps = settings.watchChats ? settings.watchedChatApps : []
        for source in Source.allCases {
            ledgers[source]?.forget { !apps.contains($0.app) }
            if source.apps.isDisjoint(with: apps) { ledgers[source] = nil }
        }
        settling.removeAll { !apps.contains($0.ending.chat.app) }
        guard !apps.isEmpty else { return }
        // First the screen: what is read a moment later was on it then.
        let view = hands.isAtMac() ? await hands.view() : nil
        var endings: [(ChatLedger.Ending, Source)] = []
        for source in Source.allCases where !source.apps.isDisjoint(with: apps) {
            var reading = await hands.read(source)
            guard !Task.isCancelled else { return }
            if case .chats(let chats) = reading {
                reading = .chats(chats.filter { apps.contains($0.app) }.map { chat in
                    var chat = chat
                    chat.isFollowed = hands.isFollowed(chat)
                    chat.wasOnScreen = view?.shows(chat) == true
                    return chat
                })
            }
            endings += ledgers[source, default: ChatLedger()].take(reading).map { ($0, source) }
        }
        let held = settling
        settling = endings.filter { $0.0.outcome == .finished }.map { (ending: $0.0, source: $0.1) }
        for (ending, source) in held {
            if ledgers[source]?.running.contains(where: { $0.key == ending.chat.key && $0.state.isActive }) == true { continue }
            var chat = ending.chat
            chat.wasOnScreen = chat.wasOnScreen || view?.shows(chat) == true
            tell(.init(chat: chat, outcome: ending.outcome), by: source)
        }
        for (ending, source) in endings where ending.outcome != .finished { tell(ending, by: source) }
    }

    private func tell(_ ending: ChatLedger.Ending, by source: Source) {
        let chat = ending.chat, now = hands.now(), title = OpenView.plain(chat.title)
        let needsInput = ending.outcome.needsInput
        told.removeAll { now.timeIntervalSince($0.at) > Self.sameWithin }
        // Two places can tell of one chat, and one of them may not know its title yet.
        let isTwice = told.contains {
            $0.app == chat.app && $0.needsInput == needsInput && $0.by != source && ($0.title == title || $0.title.isEmpty || title.isEmpty)
        }
        // Never a title.
        Self.log.notice("\(chat.app.rawValue, privacy: .public): \(String(describing: ending.outcome), privacy: .public), on screen \(chat.wasOnScreen), followed \(chat.isFollowed), twice \(isTwice)")
        guard !chat.isFollowed, !isTwice else { return }
        guard ending.outcome != .unconfirmed else { return }   // the user asked for nothing here, and that it can't tell is no news
        told.append((chat.app, title, needsInput, source, now))
        guard needsInput || !chat.wasOnScreen else { return }
        hands.announce(AgentAlert(agent: chat.agent, place: chat.place, title: chat.title, language: Language.of(chat.title).isChinese ? .zh : .standard, outcome: ending.outcome), listener())
    }

    /// The phone if the user has left the Mac. If nobody has touched it for a while they may only be reading, so then only a phone in use counts.
    func listener() -> UUID? {
        guard let phone = hands.phone() else { return nil }
        return !hands.isAtMac() || phone.isListening && hands.lastTouch() > Self.untouched ? phone.id : nil
    }

    /// Jarvis sent the message and says itself when the answer is there.
    private static func isFollowed(_ chat: SeenChat) -> Bool {
        switch chat.app {
        case .orca: return UUID(uuidString: chat.key).map(OrcaChats.shared.followed.contains) ?? false
        case .claude, .chatGPT, .harness:
            let surface: ChatSurface = chat.app == .claude ? .claudeDesktop : chat.app == .chatGPT ? .chatGPTDesktop : .harness
            let title = OpenView.plain(chat.title)
            guard let open = ChatWatch.shared.followed(in: surface) else { return false }
            return title.isEmpty || OpenView.plain(open).contains(title)
        case .terminal: return false
        }
    }
}

/// Reads the real apps, away from the main thread, and without bringing anything to the front.
@MainActor
final class ChatReaders {
    private let codex = CodexRecords(), claudeCode = ClaudeCodeRecords()
    private var openAnswers: [ChatApp: (title: String, controls: Int)] = [:]
    /// ChatGPT's list doesn't say in words what a chat is doing, so only what is open can be told. The others are looked for again.
    private var openChats: [String: (chat: SeenChat, elsewhere: Int)] = [:]

    private static func open() -> OpenApps {
        OpenApps(bundles: Dictionary(NSWorkspace.shared.runningApplications.compactMap { app in app.bundleIdentifier.map { (app.processIdentifier, $0) } }) { a, _ in a }, tree: .now())
    }

    func read(_ source: ChatScan.Source) async -> ChatLedger.Reading {
        switch source {
        case .orca: return await orca()
        case .claudeCode:
            let open = Self.open(), records = claudeCode
            return await Task.detached(priority: .utility) { records.read(open) }.value
        case .codex:
            let open = Self.open(), records = codex
            return await Task.detached(priority: .utility) { records.read(open) }.value
        case .claudeWindow: return await sidebar(of: ChatSurface.claudeDesktop, ChatSidebar.claude)
        case .harnessWindow: return await sidebar(of: ChatSurface.harness, ChatSidebar.harness)
        case .chatGPTWindow: return await chatGPT()
        }
    }

    // MARK: Windows

    private struct Target: @unchecked Sendable { let window: AXUIElement, title: String }
    /// macOS only lists the windows on the desktop the user is on. One seen before can still be read from another.
    private var seenWindows: [pid_t: [Target]] = [:]

    private func windows(of bundles: Set<String>) -> [Target]? {
        let apps = NSWorkspace.shared.runningApplications.filter { bundles.contains($0.bundleIdentifier ?? "") }
        if apps.isEmpty { return nil }
        return apps.flatMap { app in
            let listed = Self.listed(app), before = seenWindows[app.processIdentifier] ?? []
            let others = before.filter { old in !listed.contains { CFEqual($0.window, old.window) } && AX.string(old.window, kAXRoleAttribute) == kAXWindowRole }
            seenWindows[app.processIdentifier] = Array((listed + others).prefix(8))
            return seenWindows[app.processIdentifier]!
        }
    }
    private static func listed(_ app: NSRunningApplication) -> [Target] {
        let root = AX.app(app.processIdentifier, timeout: 0.5)
        // Chromium apps describe their page only once asked to.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var windows = (AX.attr(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        if let main = AX.element(root, kAXMainWindowAttribute), !windows.contains(where: { CFEqual($0, main) }) { windows.append(main) }   // also from another desktop
        return windows.map { window in
            AXUIElementSetMessagingTimeout(window, 0.5)
            return Target(window: window, title: AX.string(window, kAXTitleAttribute) ?? "")
        }
    }

    private func sidebar(of surface: ChatSurface, _ parse: @escaping @Sendable ([WindowPart]) -> [SeenChat]?) async -> ChatLedger.Reading {
        guard AXIsProcessTrusted() else { return .unreadable }
        guard let windows = windows(of: surface.bundleIDs) else { return .closed }
        for target in windows {
            guard let (parts, chats) = await Task.detached(priority: .utility, operation: { WindowPart.read(target.window).flatMap { parts in parse(parts).map { (parts, $0) } } }).value else { continue }
            return .chats(await proven(chats, in: target, showing: OpenView(app: surface.bundleIDs.first!, window: target.title, parts: parts), surface))
        }
        return .unreadable
    }

    /// The list says nothing about how the open chat ended, but its window does: a finished answer has its buttons.
    private func proven(_ chats: [SeenChat], in target: Target, showing view: OpenView, _ surface: ChatSurface) async -> [SeenChat] {
        let app: ChatApp = surface == .harness ? .harness : .claude
        guard let i = chats.firstIndex(where: view.shows),
              chats[i].state == .running || openAnswers[app]?.title == chats[i].key else {
            openAnswers[app] = nil
            return chats
        }
        guard let sample = await Task.detached(priority: .utility, operation: { DesktopChatWindow(element: target.window).sample() }).value else { return chats }
        var chats = chats
        if chats[i].state == .running {
            if openAnswers[app]?.title != chats[i].key { openAnswers[app] = (chats[i].key, sample.responseControls) }
        } else if !sample.generating, let before = openAnswers[app], Self.isAnswered(sample, before: before.controls) {
            if chats[i].state == .quiet || chats[i].state == .ended(.finished) {
                let hasNewQuestion = sample.responseControls > before.controls && sample.turns.last?.replyQuestion == true
                chats[i].state = .ended(hasNewQuestion ? .needsInput(.question) : .finished)
            }
        }
        return chats
    }
    static func isAnswered(_ sample: ChatProgress.Sample, before: Int) -> Bool {
        !sample.generating && (sample.turns.last?.answered ?? (sample.responseControls > before))
    }

    /// How long another chat may be open before nothing can be said about this one: 10 minutes.
    nonisolated static let elsewhereLimit = ChatLedger.looks(in: 10 * 60)

    private func chatGPT() async -> ChatLedger.Reading {
        guard AXIsProcessTrusted() else { return .unreadable }
        guard let windows = windows(of: ChatApp.chatGPTBundles) else { (openChats, wasInFront) = ([:], false); return .closed }
        // Its windows are large, and a chat only begins while somebody is in it.
        let isInFront = ChatApp.chatGPTBundles.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
        defer { wasInFront = isInFront }
        guard isInFront || wasInFront || !openChats.isEmpty else { return .chats([]) }
        for target in windows {
            guard let sample = await Task.detached(priority: .utility, operation: { DesktopChatWindow(element: target.window).sample() }).value else { continue }
            return .chats(Self.follow(&openChats, seeing: sample, in: NSRunningApplication(processIdentifier: AX.pid(target.window))?.bundleIdentifier))
        }
        return .unreadable
    }
    private var wasInFront = false

    /// The open chat is all that can be seen. One that was at work and isn't open now is still on its way, as far as anybody knows.
    /// `app`: whose window it is.
    nonisolated static func follow(_ known: inout [String: (chat: SeenChat, elsewhere: Int)], seeing sample: ChatProgress.Sample, in app: String? = nil) -> [SeenChat] {
        // What was asked last stays the same, while a new chat gets its title only after a moment.
        let turns = sample.turns.map { "chatgpt \($0.said)" }, newest = turns.last ?? "chatgpt " + sample.conversation
        // Somebody who asks on before the answer is there hears of both at the end. The title has to fit as well, as "continue" is said in many chats.
        let key = known[newest] != nil ? newest : turns.last { known[$0]?.chat.title == sample.conversation } ?? newest
        var seen: [SeenChat] = []
        for (other, var one) in known where other != key {
            one.elsewhere += 1
            one.chat.state = one.elsewhere < elsewhereLimit ? .waiting : .quiet
            known[other] = one.elsewhere < elsewhereLimit + ChatLedger.doubtLimit ? one : nil
            if known[other] != nil { seen.append(one.chat) }
        }
        if sample.generating || known[key] != nil {
            let state: SeenChat.State
            if sample.generating {
                state = .running
            } else if let turn = sample.turns.last, turn.answered {
                state = .ended(turn.replyQuestion ? .needsInput(.question) : .finished)
            } else {
                state = .quiet
            }
            let chat = SeenChat(app: .chatGPT, key: key, agent: "ChatGPT", place: .desktop, title: sample.conversation, state: state, host: app)
            known[key] = state.isActive || state == .quiet ? (chat, 0) : nil
            seen.append(chat)
        }
        return seen
    }

    /// What the user has in front of them.
    static func view() async -> OpenView? {
        guard AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication, let app = front.bundleIdentifier else { return nil }
        let root = AX.app(front.processIdentifier, timeout: 0.5)
        guard let window = AX.element(root, kAXFocusedWindowAttribute) ?? AX.element(root, kAXMainWindowAttribute) else { return OpenView(app: app) }
        AXUIElementSetMessagingTimeout(window, 0.5)
        let target = Target(window: window, title: AX.string(window, kAXTitleAttribute) ?? "")
        let isChatApp = app == ClaudeCodeRecords.orca || ChatSurface.allCases.contains { $0.bundleIDs.contains(app) }
        guard isChatApp else { return OpenView(app: app, titles: [target.title]) }
        let parts = await Task.detached(priority: .utility) { WindowPart.read(target.window, upTo: 8000, untilPage: ChatApp.chatGPTBundles.contains(app)) }.value
        return OpenView(app: app, window: target.title, parts: parts ?? [])
    }

    // MARK: Orca

    struct OrcaAgent: Decodable {
        let orcaSessionId: UUID?, paneKey: String?, agent: String, state: String, workspace: String?, repo: String?, title: String?, updatedAt: Double?
        let lastAssistantMessage: String?
        private struct Listing: Decodable { let agents: [OrcaAgent] }
        static func all() async throws -> [OrcaAgent] { let listing: Listing = try await OrcaChats.shared.run(["agent", "list"]); return listing.agents }

        var place: String { OrcaChats.Chat.spokenPlace(repo: repo ?? "", workspace: workspace ?? "") }
        /// `ending` looks up how it really ended, as Orca also calls a chat done that was stopped or failed.
        func seen(ending: () -> AgentAlert.Outcome) -> SeenChat? {
            guard let key = orcaSessionId?.uuidString ?? paneKey else { return nil }
            let now: SeenChat.State = switch state {
            case "working": .running
            case "blocked", "waiting": .needsInput(.input)
            case "done": .ended(ending())
            default: .quiet
            }
            return SeenChat(app: .orca, key: key, agent: agent == "codex" ? "Codex" : agent.capitalized, place: .orca(place), title: title ?? "", state: now, host: ClaudeCodeRecords.orca)
        }
    }
    private var working: Set<String> = []
    private var firstReplies: [String: Int] = [:]

    private func orca() async -> ChatLedger.Reading {
        guard NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == ClaudeCodeRecords.orca }) else {
            (working, firstReplies) = ([], [:])
            return .closed
        }
        guard let agents = try? await OrcaAgent.all() else { return .unreadable }
        // Only for those that were at work a moment ago is it worth a look into the records.
        let over = agents.filter { $0.state == "done" && working.contains($0.orcaSessionId?.uuidString ?? $0.paneKey ?? "") }
        let records = claudeCode, codex = codex
        let unanswered = Set(over.filter { one in
            (one.orcaSessionId?.uuidString ?? one.paneKey).flatMap { firstReplies[$0] } == one.lastAssistantMessage.hashValue
        }.compactMap { $0.orcaSessionId?.uuidString ?? $0.paneKey })
        let outcomes: [String: AgentAlert.Outcome] = over.isEmpty ? [:] : await Task.detached(priority: .utility) {
            var found: [String: AgentAlert.Outcome] = [:]
            for one in over {
                guard let key = one.orcaSessionId?.uuidString ?? one.paneKey else { continue }
                let time = Date(timeIntervalSince1970: (one.updatedAt ?? 0) / 1000)
                // Orca also shows a chat at work while it is only made shorter.
                if one.agent == "claude", unanswered.contains(key), records.wasCompacted(near: time) { found[key] = .unconfirmed; continue }
                let endings = one.agent == "codex" ? codex.endings(from: "orca_desktop", near: time, within: 15)
                    : one.agent == "claude" ? (records.sessions() ?? []).filter { $0.entry == "orca" && $0.status == "idle" && abs($0.since.timeIntervalSince(time)) < 15 }.map { records.ending(of: $0.id) } : []
                found[key] = Self.agreed(endings)
            }
            return found
        }.value
        let seen = agents.compactMap { one in
            one.seen {
                let key = one.orcaSessionId?.uuidString ?? one.paneKey ?? ""
                let outcome = outcomes[key] ?? .finished
                if outcome == .finished, let before = firstReplies[key], let reply = one.lastAssistantMessage,
                   before != one.lastAssistantMessage.hashValue, AgentAlert.Attention.inReply(reply) != nil {
                    return .needsInput(.question)
                }
                return outcome
            }
        }
        working = Set(seen.filter { $0.state.isActive }.map(\.key))
        firstReplies = firstReplies.filter { working.contains($0.key) }
        for one in agents {
            guard let key = one.orcaSessionId?.uuidString ?? one.paneKey, working.contains(key), firstReplies[key] == nil else { continue }
            firstReplies[key] = one.lastAssistantMessage.hashValue
        }
        return .chats(seen)
    }
    /// With no record Orca's word counts. Several that ended at the same moment only help if they say the same.
    nonisolated static func agreed(_ endings: [AgentAlert.Outcome]) -> AgentAlert.Outcome {
        guard let first = endings.first else { return .finished }
        return endings.allSatisfy { $0 == first } ? first : .unconfirmed
    }
}
