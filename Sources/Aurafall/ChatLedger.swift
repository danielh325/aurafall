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
        /// For a yes, or for an answer from the user. Not over.
        case waiting
        case ended(AgentAlert.Outcome)
        /// Not at work any more, but nothing says how it ended.
        case quiet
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
}

/// Remembers the chats of one app that were seen at work, and says once how each ended. Chats that were over already are never in it.
struct ChatLedger {
    enum Reading { case chats([SeenChat]), unreadable, closed }
    struct Ending: Equatable { let chat: SeenChat, outcome: AgentAlert.Outcome }
    private struct Entry { var chat: SeenChat, doubts = 0, looks = 0 }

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
        gaveUp.formIntersection(chats.filter { $0.state == .running || $0.state == .waiting }.map(\.key))
        for chat in Self.numbered(chats) { seen[chat.key] = chat }
        takeNewName(seen)
        for (key, entry) in entries {
            guard var now = seen[key] else {
                doubt(key, entry, &endings)
                continue
            }
            now.isFollowed = now.isFollowed || entry.chat.isFollowed
            switch now.state {
            case .running, .waiting:
                entries[key] = entry.looks < Self.lookLimit ? Entry(chat: now, looks: entry.looks + 1) : nil
                if entries[key] == nil { gaveUp.insert(key); endings.append(Ending(chat: now, outcome: .unconfirmed)) }
            case .ended(let outcome):
                entries[key] = nil
                endings.append(Ending(chat: now, outcome: outcome))
            case .quiet:
                now.wasOnScreen = now.wasOnScreen || entry.chat.wasOnScreen
                doubt(key, Entry(chat: now, doubts: entry.doubts, looks: entry.looks), &endings)
            }
        }
        for (key, chat) in seen where chat.state == .running && entries[key] == nil && !gaveUp.contains(key) { entries[key] = Entry(chat: chat) }
        return endings
    }

    private mutating func doubt(_ key: String, _ entry: Entry, _ endings: inout [Ending]) {
        let doubts = entry.doubts + 1
        entries[key] = doubts < Self.doubtLimit ? Entry(chat: entry.chat, doubts: doubts, looks: entry.looks) : nil
        if doubts >= Self.doubtLimit { endings.append(Ending(chat: entry.chat, outcome: .unconfirmed)) }
    }

    /// Two chats of the same name can't be told apart, but how many of them still work can.
    private static func numbered(_ chats: [SeenChat]) -> [SeenChat] {
        func order(_ state: SeenChat.State) -> Int { switch state { case .running: 0; case .waiting: 1; case .quiet: 2; case .ended: 3 } }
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
        let new = seen.values.filter { !$0.hasLastingKey && $0.state == .running && entries[$0.key] == nil }
        guard gone.count == 1, new.count == 1, let (old, entry) = gone.first, let chat = new.first else { return }
        entries[old] = nil
        entries[chat.key] = Entry(chat: entry.chat, looks: entry.looks)
    }
}
