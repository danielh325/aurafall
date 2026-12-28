import AppKit
import ApplicationServices

/// Developer check: `--check-chats <seconds> <file>` looks for chats as the app does and writes down what it sees, without titles. Nothing is announced.
@MainActor
enum ChatScanCheck {
    static func checkIfAsked() {
        let arguments = CommandLine.arguments
        guard let i = arguments.firstIndex(of: "--check-chats"), i + 2 < arguments.count, let seconds = Double(arguments[i + 1]) else { return }
        FileManager.default.createFile(atPath: arguments[i + 2], contents: nil)
        guard let file = FileHandle(forWritingAtPath: arguments[i + 2]) else { exit(1) }
        func note(_ line: String) { try? file.write(contentsOf: Data((line + "\n").utf8)) }
        note("access to windows: \(AXIsProcessTrusted())")
        Task {
            let readers = ChatReaders(), began = Date()
            var looks: Set<String> = [], ledgers: [ChatScan.Source: ChatLedger] = [:], last: [ChatScan.Source: String] = [:]
            func name(_ chat: SeenChat) -> String { "\(chat.app.rawValue) …\(chat.key.suffix(5)) (title of \(chat.title.count))" }
            while Date().timeIntervalSince(began) < seconds {
                let start = Date(), view = await ChatReaders.view(), time = String(format: "%5.0f s", Date().timeIntervalSince(began))
                if last.isEmpty { note("\(time) in front: \(view?.app ?? "unknown"), read in \(String(format: "%.2f", Date().timeIntervalSince(start))) s") }
                for source in ChatScan.Source.allCases {
                    let start = Date(), reading = await readers.read(source), took = String(format: "%.2f", Date().timeIntervalSince(start))
                    var text: String
                    switch reading {
                    case .closed: text = "not open"
                    case .unreadable: text = "unreadable"
                    case .chats(let chats):
                        let busy = chats.filter { $0.state == .running || $0.state == .waiting }
                        text = "\(chats.count) chats" + busy.map { ", \(name($0)) \($0.state)\(view?.shows($0) == true ? " on screen" : "")" }.sorted().joined()
                    }
                    if last[source] != text { note("\(time) \(source.rawValue): \(text) [\(took) s]"); last[source] = text }
                    for ending in ledgers[source, default: ChatLedger()].take(reading) { note("\(time) \(source.rawValue): ENDED \(name(ending.chat)) \(ending.outcome)\(view?.shows(ending.chat) == true ? " on screen" : "")") }
                }
                for look in await marks() where !looks.contains(look) { looks.insert(look); note("\(time) ChatGPT row mark: \(look)") }
                try? await Task.sleep(for: .seconds(5))
            }
            exit(0)
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.run()
    }

    /// What ChatGPT's list has in front of its titles, as roles, sizes and class names. Never a label.
    private static func marks() async -> Set<String> {
        guard let app = NSWorkspace.shared.runningApplications.first(where: { ChatApp.chatGPTBundles.contains($0.bundleIdentifier ?? "") }),
              let window = AX.element(AX.app(app.processIdentifier, timeout: 0.5), kAXMainWindowAttribute), let parts = WindowPart.read(window, upTo: 8000) else { return [] }
        var found: Set<String> = []
        for i in parts.indices where parts[i].role == kAXButtonRole && parts[i].classes.contains("sidebar-item") {
            let inside = parts[(i + 1)...].prefix { $0.depth > parts[i].depth }.prefix { $0.role != kAXStaticTextRole }
            found.insert(inside.map { "\($0.role)[\($0.label.count)] .\($0.classes.prefix(140))" }.joined(separator: " > "))
        }
        return found
    }
}
