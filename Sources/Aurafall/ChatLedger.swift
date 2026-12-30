import Foundation

/// Where a chat can be found. Each has a switch of its own. Another app takes a case here and a reader in `ChatScan`.
enum ChatApp: String, CaseIterable, Identifiable {
    case claude, chatGPT = "chatgpt", harness, orca, terminal
    var id: String { rawValue }
    var name: String {
        switch self {
        case .claude: "Claude"
        case .chatGPT: "ChatGPT"
        case .harness: "DeepSeek Harness"
        case .orca: "Orca"
        case .terminal: "Claude Code and Codex in a terminal"
        }
    }
}

/// A chat as an app shows it at this moment.
struct SeenChat: Equatable {
    enum State: Equatable {
        case running
        /// The source cannot tell what the chat is waiting for.
        case waiting
        case needsInput(AgentAlert.Attention)
        case ended(AgentAlert.Outcome)
        /// Not at work any more, but nothing says how it ended.
        case quiet

        var isActive: Bool {
            switch self {
            case .running, .waiting, .needsInput: true
            case .ended, .quiet: false
            }
        }
    }
    var app: ChatApp
    /// Stays the same while it runs, if the app has something like that. Else it is made of the title.
    var key: String
    var hasLastingKey = true
    var agent: String
    var place: AgentAlert.Place?
    var title: String
    var state: State
    /// Jarvis sent the message itself and tells the user already.
    var isFollowed = false
    /// The user had it in front of them when it was last looked at. Lists drop the mark of a finished chat once it has been opened.
    var wasOnScreen = false
    /// The app whose window shows it.
    var host: String?
    /// When it asked last. A chat can go on working and ask again.
    var askedAt: Date?
}

/// Remembers live chats, when they need input, and how they ended.
struct ChatLedger {
    enum Reading { case chats([SeenChat]), unreadable, closed }
    struct Ending: Equatable { let chat: SeenChat, outcome: AgentAlert.Outcome }
    private struct Entry { var chat: SeenChat, doubts = 0, looks = 0, asked = false }

    /// Looks in a row, for 30 seconds. Lists are redrawn while they are being read, and a chat may be between two states.
    static let doubtLimit = looks(in: 30)
    /// A minimised window or a locked Mac hides a chat for longer without anything being wrong: 10 minutes.
    static let blindLimit = looks(in: 10 * 60)
    /// Nothing is followed for ever: 12 hours.
    static let lookLimit = looks(in: 12 * 3600)

    /// Seconds from one look to the next.
    static let every = 5
    static func looks(in seconds: Int) -> Int { seconds / every }

    private var entries: [String: Entry] = [:]
    private var blind = 0
    private var gaveUp: Set<String> = []   // still at work, but told about already

    var running: [SeenChat] { entries.values.map(\.chat) }
    mutating func forget(where isGone: (SeenChat) -> Bool) { entries = entries.filter { !isGone($0.value.chat) } }

    mutating func take(_ reading: Reading) -> [Ending] {
        switch reading {
        case .unreadable:
            blind += 1
            return blind < Self.blindLimit ? [] : giveUp()
        case .closed:
            return giveUp()
        case .chats(let chats):
            blind = 0
            return take(chats)
        }
    }

    private mutating func giveUp() -> [Ending] {
        defer { (entries, blind) = ([:], 0) }
        return entries.values.map { Ending(chat: $0.chat, outcome: .unconfirmed) }
    }

    private mutating func take(_ chats: [SeenChat]) -> [Ending] {
        var seen: [String: SeenChat] = [:], endings: [Ending] = []
        gaveUp.formIntersection(chats.filter { $0.state.isActive }.map(\.key))
        for chat in Self.numbered(chats) { seen[chat.key] = chat }
        takeNewName(seen)
        for (key, entry) in entries {
            guard var now = seen[key] else {
                doubt(key, entry, &endings)
                continue
            }
            now.isFollowed = now.isFollowed || entry.chat.isFollowed
            if now.hasLastingKey, AgentAlert.isClipped(now.title), !AgentAlert.brief(entry.chat.title).isEmpty {
                let prefix = OpenView.plain(now.title)
                if !prefix.isEmpty, OpenView.plain(entry.chat.title).hasPrefix(prefix) { now.title = entry.chat.title }
            }
            switch now.state {
            case .running, .waiting, .needsInput:
                guard entry.looks < Self.lookLimit else {
                    entries[key] = nil
                    gaveUp.insert(key)
                    endings.append(Ending(chat: now, outcome: .unconfirmed))
                    continue
                }
                var asked = now.state != .running && entry.asked && now.askedAt == entry.chat.askedAt
                if case .needsInput(let attention) = now.state, !asked {
                    endings.append(Ending(chat: now, outcome: .needsInput(attention)))
                    asked = true
                }
                entries[key] = Entry(chat: now, looks: entry.looks + 1, asked: asked)
            case .ended(let outcome):
                entries[key] = nil
                if !outcome.needsInput || !entry.asked { endings.append(Ending(chat: now, outcome: outcome)) }
            case .quiet:
                now.wasOnScreen = now.wasOnScreen || entry.chat.wasOnScreen
                doubt(key, Entry(chat: now, doubts: entry.doubts, looks: entry.looks, asked: entry.asked), &endings)
            }
        }
        for (key, chat) in seen where entries[key] == nil && !gaveUp.contains(key) {
            if chat.state == .running { entries[key] = Entry(chat: chat) }
            if case .needsInput(let attention) = chat.state {
                entries[key] = Entry(chat: chat, asked: true)
                endings.append(Ending(chat: chat, outcome: .needsInput(attention)))
            }
        }
        return endings
    }

    private mutating func doubt(_ key: String, _ entry: Entry, _ endings: inout [Ending]) {
        let doubts = entry.doubts + 1
        entries[key] = doubts < Self.doubtLimit ? Entry(chat: entry.chat, doubts: doubts, looks: entry.looks, asked: entry.asked) : nil
        if doubts >= Self.doubtLimit { endings.append(Ending(chat: entry.chat, outcome: .unconfirmed)) }
    }

    /// Two chats of the same name can't be told apart, but how many of them still work can.
    private static func numbered(_ chats: [SeenChat]) -> [SeenChat] {
        func order(_ state: SeenChat.State) -> Int { switch state { case .needsInput: 0; case .running: 1; case .waiting: 2; case .quiet: 3; case .ended: 4 } }
        var counts: [String: Int] = [:]
        return chats.enumerated().sorted { (order($0.element.state), $0.offset) < (order($1.element.state), $1.offset) }.map { _, chat in
            guard !chat.hasLastingKey else { return chat }
            counts[chat.key, default: 0] += 1
            var one = chat
            one.key += "#\(counts[chat.key]!)"
            return one
        }
    }

    /// Where the title is all there is: one known chat is gone and an unknown one is at work, so it was renamed. With more than one of either it is anybody's guess,
    /// and a finished one with an unknown name may be an older chat that has only now come into view.
    private mutating func takeNewName(_ seen: [String: SeenChat]) {
        let gone = entries.filter { !$0.value.chat.hasLastingKey && seen[$0.key] == nil }
        let new = seen.values.filter { !$0.hasLastingKey && $0.state.isActive && entries[$0.key] == nil }
        guard gone.count == 1, new.count == 1, let (old, entry) = gone.first, let chat = new.first else { return }
        entries[old] = nil
        entries[chat.key] = Entry(chat: entry.chat, looks: entry.looks, asked: entry.asked)
    }
}
