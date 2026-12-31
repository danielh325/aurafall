import Foundation

/// The last things that happened to hands-free and to requests from this iPhone. Never a sound or a word that was said.
nonisolated struct Diary {
    enum Kind: String, Codable {
        case nearly, resumed, on, off, heard, mac, sent, over, notOver, blocked, busy, deaf

        var isTrouble: Bool { [.blocked, .busy, .deaf].contains(self) }
        var text: String {
            switch self {
            case .nearly: String(localized: "Checked a possible greeting with your Mac")
            case .resumed: String(localized: "Resumed after an interruption")
            case .on: String(localized: "Listening")
            case .off: String(localized: "Stopped listening")
            case .heard: String(localized: "Recognized")
            case .mac: String(localized: "Your Mac answered instead")
            case .sent: String(localized: "Request to your Mac")
            case .over: String(localized: "You talked over the reply")
            case .notOver: String(localized: "Heard something over the reply, but went on")
            case .blocked: String(localized: "Another app took the microphone")
            case .busy: String(localized: "The microphone wasn’t available")
            case .deaf: String(localized: "Speech recognition wasn’t available")
            }
        }
    }

    struct Entry: Codable, Equatable {
        let at: Date, kind: Kind, detail: String
        var text: String { detail.isEmpty ? kind.text : "\(kind.text) (\(detail))" }
    }

    static let most = 200
    /// Newest first.
    private(set) var entries: [Entry]
    private let file: URL

    /// Not among the settings, because those go into backups and this stays on the iPhone.
    init(file: URL = .cachesDirectory.appending(path: "diary.json")) {
        self.file = file
        entries = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))) ?? []
    }

    mutating func note(_ kind: Kind, _ detail: String = "") {
        if kind.isTrouble, entries.first?.kind == kind { return }   // the same trouble again and again is one entry
        entries = Array(([Entry(at: .now, kind: kind, detail: detail)] + entries).prefix(Self.most))
        keep()
    }

    mutating func clear() {
        entries = []
        keep()
    }

    /// To send to somebody who can make sense of it.
    func text(about: String) -> String {
        ([about] + entries.map { "\($0.at.formatted(date: .numeric, time: .standard))  \($0.text)" }).joined(separator: "\n")
    }

    private func keep() { try? JSONEncoder().encode(entries).write(to: file, options: .atomic) }   // if it can't be kept, only this list is lost
}
