import Foundation
import os

/// What runs on this Mac and who started it.
struct ProcessTree: Sendable {
    let parents: [pid_t: pid_t], names: [pid_t: String]

    static func now() -> ProcessTree {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_ALL], size = 0
        guard sysctl(&query, 3, nil, &size, nil, 0) == 0 else { return ProcessTree(parents: [:], names: [:]) }
        size += 64 * MemoryLayout<kinfo_proc>.stride   // some may start in between
        var all = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard sysctl(&query, 3, &all, &size, nil, 0) == 0 else { return ProcessTree(parents: [:], names: [:]) }
        var parents: [pid_t: pid_t] = [:], names: [pid_t: String] = [:]
        for one in all.prefix(size / MemoryLayout<kinfo_proc>.stride) {
            let pid = one.kp_proc.p_pid
            parents[pid] = one.kp_eproc.e_ppid
            names[pid] = withUnsafeBytes(of: one.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        return ProcessTree(parents: parents, names: names)
    }

    /// The process itself, what started it, and so on.
    func line(of pid: pid_t) -> [pid_t] {
        var line: [pid_t] = [], next: pid_t? = pid
        while let pid = next, pid > 1, line.count < 40, !line.contains(pid) { line.append(pid); next = parents[pid] }
        return line
    }
}

/// The apps that are open, and which process is Jarvis.
struct OpenApps: Sendable {
    var bundles: [pid_t: String]
    var tree: ProcessTree
    var me = ProcessInfo.processInfo.processIdentifier

    func has(_ ids: Set<String>) -> Bool { bundles.values.contains(where: ids.contains) }
    /// The app a program runs in, such as Terminal. Nil if Jarvis started it.
    func host(of pid: pid_t) -> String? {
        let line = tree.line(of: pid)
        return line.contains(me) ? nil : line.lazy.compactMap { bundles[$0] }.first
    }
}

/// How the last turn in a file ended.
enum LogTail {
    /// The whole lines at the end of a file, from `start` on if there is one, and where they end.
    static func lines(of file: URL, last limit: Int, from start: UInt64? = nil) -> (lines: [Data], end: UInt64)? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let floor = size > UInt64(limit) ? size - UInt64(limit) : 0, from = max(floor, min(start ?? 0, size))
        guard (try? handle.seek(toOffset: from)) != nil, let data = try? handle.readToEnd() ?? Data() else { return nil }
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) }
        var end = size
        if let last = lines.last, data.last != 0x0A { end -= UInt64(last.count); lines.removeLast() }   // still being written
        if from > 0, from != start, !lines.isEmpty { lines.removeFirst() }
        return (lines, end)
    }

    static func first(of file: URL, limit: Int = 2_000_000) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var line = Data()
        while line.count < limit, let part = try? handle.read(upToCount: 65_536), !part.isEmpty {
            if let end = part.firstIndex(of: 0x0A) { return line + part[..<end] }
            line += part
        }
        return nil
    }
    static func json(_ line: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] }
}

/// Claude Code writes down for each session whether it is busy.
struct ClaudeCodeRecords: Sendable {
    var home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")

    struct Session { let id: String, pid: pid_t, name: String, entry: String, status: String, since: Date }

    /// Chats are looked at every few seconds, and an idle one's file stays as it is.
    private struct Known { let file: URL, size: UInt64, changed: Date, ending: AgentAlert.Outcome }
    private let known = OSAllocatedUnfairLock<[String: Known]>(uncheckedState: [:])

    func sessions() -> [Session]? {
        let folder = home.appendingPathComponent("sessions")
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return nil }
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            guard let data = try? Data(contentsOf: file), let d = LogTail.json(data), let id = d["sessionId"] as? String, let pid = d["pid"] as? Int else { return nil }
            let at = (d["statusUpdatedAt"] ?? d["updatedAt"]) as? Double ?? 0
            return Session(id: id, pid: pid_t(pid), name: d["name"] as? String ?? "", entry: d["entrypoint"] as? String ?? "", status: d["status"] as? String ?? "", since: Date(timeIntervalSince1970: at / 1000))
        }
    }

    /// Those in the Claude app and in terminals. Orca tells about its own, and programs that use Claude aren't chats.
    func read(_ open: OpenApps) -> ChatLedger.Reading {
        guard let sessions = sessions() else { return FileManager.default.fileExists(atPath: home.path) ? .unreadable : .closed }
        return .chats(sessions.compactMap { one in
            guard !one.entry.hasPrefix("sdk"), one.entry != "orca", open.tree.parents[one.pid] != nil, let host = open.host(of: one.pid), host != Self.orca else { return nil }
            let isDesktop = one.entry == "claude-desktop"
            let state: SeenChat.State = switch one.status {
            case "busy": hasOpenQuestion(in: one.id) ? .needsInput(.question) : .running
            case "idle": .ended(ending(of: one.id))
            default: hasOpenQuestion(in: one.id) ? .needsInput(.question) : .waiting
            }
            return SeenChat(app: isDesktop ? .claude : .terminal, key: one.id, agent: "Claude Code", place: isDesktop ? .desktop : .terminal, title: one.name, state: state, host: host)
        })
    }
    static let orca = "com.stablyai.orca"

    private func transcript(for session: String) -> URL? {
        let projects = home.appendingPathComponent("projects")
        let folders = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.map { $0.appendingPathComponent(session + ".jsonl") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Whether a chat was made shorter with /compact at about that time and has said nothing since. That is no answer.
    func wasCompacted(near time: Date, within seconds: TimeInterval = 20) -> Bool {
        let projects = home.appendingPathComponent("projects"), keys: [URLResourceKey] = [.contentModificationDateKey]
        let folders = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.lazy.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: keys)) ?? [] }.contains { file in
            guard file.pathExtension == "jsonl", let changed = try? file.resourceValues(forKeys: Set(keys)).contentModificationDate, changed > time.addingTimeInterval(-seconds),
                  let (lines, _) = LogTail.lines(of: file, last: 400_000) else { return false }
            for line in lines.reversed() {
                if Self.turn(line)?.type == "assistant" { return false }
                guard line.range(of: Data("compact_boundary".utf8)) != nil, let mark = LogTail.json(line), mark["subtype"] as? String == "compact_boundary" else { continue }
                let at = (mark["timestamp"] as? String).flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
                return at.map { abs($0.timeIntervalSince(time)) < seconds } ?? false
            }
            return false
        }
    }

    private static func turn(_ line: Data) -> (type: String, content: [String: Any], failed: Bool)? {
        guard let data = LogTail.json(line), let type = data["type"] as? String, type == "assistant" || type == "user",
              data["isSidechain"] as? Bool != true, data["isMeta"] as? Bool != true,
              let content = data["message"] as? [String: Any] else { return nil }
        return (type, content, data["isApiErrorMessage"] as? Bool == true)
    }

    private func hasOpenQuestion(in session: String) -> Bool {
        guard let file = transcript(for: session), let (lines, _) = LogTail.lines(of: file, last: 200_000) else { return false }
        for line in lines.reversed() {
            guard let turn = Self.turn(line) else { continue }
            guard turn.type == "assistant", !turn.failed, let parts = turn.content["content"] as? [[String: Any]] else { return false }
            return parts.contains { $0["type"] as? String == "tool_use" && $0["name"] as? String == "AskUserQuestion" }
        }
        return false
    }

    func ending(of session: String) -> AgentAlert.Outcome {
        let last = known.withLockUnchecked { $0[session] }
        if let last, let now = Self.stamp(last.file), now == (last.size, last.changed) { return last.ending }
        // The stamp comes first: what is written while reading counts as new next time.
        guard let file = transcript(for: session), let (size, changed) = Self.stamp(file) else { return .unconfirmed }
        let ending = ending(in: file)
        known.withLockUnchecked { $0[session] = Known(file: file, size: size, changed: changed, ending: ending) }
        return ending
    }

    private static func stamp(_ file: URL) -> (size: UInt64, changed: Date)? {
        guard let now = try? FileManager.default.attributesOfItem(atPath: file.path), let size = now[.size] as? UInt64, let changed = now[.modificationDate] as? Date else { return nil }
        return (size, changed)
    }

    /// From the end of what was said. Idle alone could also mean that the user stopped it.
    private func ending(in file: URL) -> AgentAlert.Outcome {
        for limit in [200_000, 3_000_000] {
            guard let (lines, _) = LogTail.lines(of: file, last: limit) else { return .unconfirmed }
            for line in lines.reversed() where line.range(of: Data(#""message""#.utf8)) != nil {
                guard let (type, message, failed) = Self.turn(line) else { continue }
                let parts = message["content"] as? [[String: Any]]
                let text = message["content"] as? String ?? parts?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? ""
                if type == "user" { return text.contains("[Request interrupted by user") ? .cancelled : .unconfirmed }
                if failed { return .failed }
                switch message["stop_reason"] as? String {
                case "end_turn", "stop_sequence": return AgentAlert.Attention.inReply(text) == nil ? .finished : .needsInput(.question)
                case "refusal", "max_tokens": return .failed
                default: return .unconfirmed
                }
            }
        }
        return .unconfirmed
    }
}

/// Codex, and the ChatGPT app for longer work, write each turn down as it begins and ends.
final class CodexRecords: @unchecked Sendable {   // guarded by `lock`
    private let lock = NSLock()
    private struct Known { var id = "", from = "", isChat = false, end: UInt64 = 0, turn: Turn? }
    struct Turn { var state: SeenChat.State, at: Date }
    private let home: URL
    private var known: [URL: Known] = [:]
    private var titles: [String: String] = [:], titlesRead: Date?

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")) { self.home = home }

    /// A turn that began longer ago without a word since was cut off, by a crash perhaps.
    private static let freshFor: TimeInterval = 10 * 60

    func read(_ open: OpenApps, now: Date = Date()) -> ChatLedger.Reading {
        lock.lock(); defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: home.path) else { return .closed }
        refresh(now)
        let terminal = open.tree.names.filter { $0.value == "codex" }.keys.lazy.compactMap { open.host(of: $0) }.first { $0 != ClaudeCodeRecords.orca && !ChatApp.chatGPTBundles.contains($0) }
        return .chats(known.compactMap { _, file in
            guard file.isChat, let turn = file.turn else { return nil }
            let isDesktop = file.from.hasSuffix("work_desktop") || file.from.lowercased() == "codex desktop"
            // Orca tells about its own, and what other programs start isn't a chat.
            guard isDesktop || (file.from.hasPrefix("codex_cli") || file.from.hasPrefix("codex-tui") || file.from.hasPrefix("codex_tui")) else { return nil }
            guard let host = isDesktop ? open.bundles.values.first(where: ChatApp.chatGPTBundles.contains) : terminal else { return nil }
            return SeenChat(app: isDesktop ? .chatGPT : .terminal, key: file.id, agent: isDesktop ? "ChatGPT" : "Codex", place: isDesktop ? .desktop : .terminal, title: titles[file.id] ?? "", state: turn.state, host: host, askedAt: turn.state == .needsInput(.question) ? turn.at : nil)
        })
    }

    /// How the turns ended that were over at about that time, in the chats that `from` started.
    func endings(from: String, near time: Date, within seconds: TimeInterval, now: Date = Date()) -> [AgentAlert.Outcome] {
        lock.lock(); defer { lock.unlock() }
        refresh(now)
        return known.values.compactMap { file in
            guard file.isChat, file.from == from, let turn = file.turn, abs(turn.at.timeIntervalSince(time)) < seconds, case .ended(let outcome) = turn.state else { return nil }
            return outcome
        }
    }

    private func refresh(_ now: Date) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = FileManager.default.enumerator(at: home.appendingPathComponent("sessions"), includingPropertiesForKeys: keys)?.compactMap { $0 as? URL } ?? []
        var isNew = false
        for file in files where file.pathExtension == "jsonl" {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), let changed = values.contentModificationDate, let size = values.fileSize else { continue }
            var one: Known
            if let old = known[file] {
                if UInt64(size) == old.end { continue }
                one = old
            } else {
                guard now.timeIntervalSince(changed) < Self.freshFor, let line = LogTail.first(of: file), let meta = LogTail.json(line)?["payload"] as? [String: Any] else { continue }
                let source = meta["source"]
                one = Known(id: (meta["id"] ?? meta["session_id"]) as? String ?? file.lastPathComponent, from: meta["originator"] as? String ?? "",
                            isChat: !(source is [String: Any]) && source as? String != "exec" && meta["parent_thread_id"] as? String == nil)
                isNew = true
            }
            if one.isChat { look(at: file, &one) } else { one.end = UInt64(size) }
            known[file] = one
        }
        if isNew || titlesRead.map({ now.timeIntervalSince($0) > 30 }) ?? true { readTitles(); titlesRead = now }
    }

    private func look(at file: URL, _ one: inout Known) {
        let isKnown = one.end > 0
        for limit in isKnown ? [32_000_000] : [500_000, 16_000_000] {
            guard let (lines, end) = LogTail.lines(of: file, last: limit, from: isKnown ? one.end : nil) else { return }
            one.end = end
            if let turn = lines.reversed().lazy.compactMap(Self.turn).first { one.turn = turn; return }
        }
    }

    private static let marks = ["task_started", "task_complete", "turn_aborted", "request_user_input", "request_user_input_async"].map { Data("\"\($0)\"".utf8) }
    static func turn(_ line: Data) -> Turn? {
        guard marks.contains(where: { line.range(of: $0) != nil }), let d = LogTail.json(line), let event = d["payload"] as? [String: Any] else { return nil }
        let at = (d["timestamp"] as? String).flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) } ?? .distantPast
        // The app's own way to ask: a card in the chat, while the turn goes on.
        if d["type"] as? String == "response_item", event["type"] as? String == "function_call", (event["name"] as? String)?.hasPrefix("request_user_input") == true { return Turn(state: .needsInput(.question), at: at) }
        guard d["type"] as? String == "event_msg" else { return nil }
        switch event["type"] as? String {
        case "task_started": return Turn(state: .running, at: at)
        case "task_complete": return Turn(state: .ended(event["error"] is [String: Any] ? .failed : .finished), at: at)
        case "turn_aborted": return Turn(state: .ended(.cancelled), at: at)
        default: return nil
        }
    }

    private func readTitles() {
        guard let (lines, _) = LogTail.lines(of: home.appendingPathComponent("session_index.jsonl"), last: 1_000_000) else { return }
        for line in lines { if let d = LogTail.json(line), let id = d["id"] as? String, let name = d["thread_name"] as? String { titles[id] = name } }
    }
}

extension ChatApp {
    static let chatGPTBundles: Set<String> = ["com.openai.chat", "com.openai.codex"]
}
