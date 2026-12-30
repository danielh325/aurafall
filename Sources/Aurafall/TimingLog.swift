import AppKit
import Combine
import CryptoKit

/// How long each request took and where the time went, to know what is worth making faster. Which app, which website and which kind of step, but never
/// what was said, typed, read or replied. Encrypted, on this Mac only, until the user exports it.
@MainActor
final class TimingLog: ObservableObject {
    /// One answer of the AI: until it began, and until it was written.
    struct Call: Codable, Equatable { var wait: Int, write: Int? }
    struct Move: Codable, Equatable { let name: String, at: Int; var ms: Int?, ok = true }
    /// All times are in milliseconds after `time`: when the user stopped talking, or sent what they had typed.
    struct Entry: Codable, Equatable {
        var time: Date, version = TimingLog.version, from: String, by: String, lang: String, words: Int
        /// The same words have the same one. Made with this Mac's secret key, so nobody can tell from it what they were.
        var task: String
        var model: String, load: Double
        var route = "ai", aiTookOver = false
        var accepted = 0, openedAhead: Int?, firstMove: Int?, firstWord: Int?, firstSound: Int?, done: Int?
        var headStart = false, droppedStarts = 0, calls: [Call] = [], moves: [Move] = []
        var apps: [String] = [], sites: [String] = []
        /// How often it waited for the user, and for how long altogether.
        var questions = 0, waited = 0
        /// What the user said meanwhile, and whether they took over or it was put right after the reply.
        var added = 0, tookOver = false, corrected = false
        var outcome = "done"
    }

    nonisolated static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    static let shared = Bundle.main.bundleIdentifier == nil
        ? TimingLog(file: FileManager.default.temporaryDirectory.appendingPathComponent("timings-\(UUID().uuidString)/timings.log"), secret: ReactionLog.Secret())
        : TimingLog(file: Agent.workDir.deletingLastPathComponent().appendingPathComponent(AppName.current).appendingPathComponent("timings.log"), secret: ReactionLog.Keychain("timings"))
    static let spans = [7, 30, 90], most = 5_000, mostMoves = 80
    /// The reply may still be read aloud, and the AI may still look at what came of it.
    static var closing: TimeInterval = 20   // tests wait less

    @Published private(set) var problem: String?
    var now: () -> Date = { Date() }   // tests change it
    var isTested = false
    var isOn: Bool { AppSettings.shared.timingLog && (BarController.isInApp || isTested) }

    let file: URL
    private let secret: ReactionLog.Secret
    private var key: SymmetricKey?
    private var phase: AnyCancellable?, reply: AnyCancellable?

    init(file: URL, secret: ReactionLog.Secret) { (self.file, self.secret) = (file, secret) }

    // MARK: One request

    private(set) var current: Entry?
    /// Which one it is. Whatever was begun for an earlier one and ends only now has nothing to do with it.
    private var number = 0
    private var stops = 0, waitingSince: Date?, closer: Task<Void, Never>?
    private var isClosing: Bool { current?.done != nil }
    /// `time` of the current one. Kept by itself, as Swift ends the app if `current` is read while something in it is being set.
    private var zero = Date()
    private func ms(_ date: Date? = nil) -> Int { Int(((date ?? now()).timeIntervalSince(zero) * 1000).rounded()) }

    /// When the words that are about to be submitted were spoken. Without it they were typed.
    private var spokenUntil: Date?
    func spoke(until end: Date?) { spokenUntil = end }
    /// Only for what is submitted now: a "yes" or "stop" is no request, and its time mustn't be left for the next one.
    func takeSpoken() -> Date? { defer { spokenUntil = nil }; return spokenUntil }

    /// A new request, or something added to the one under way. `spokenUntil`: when they stopped talking; nil if it was typed.
    func begin(_ text: String, from phone: UUID?, by how: String? = nil, spokenUntil: Date? = nil) {
        guard isOn else { return drop() }
        let session = Session.shared
        if current != nil, !isClosing {
            if how != nil, current?.route == "task shortcut" { return }   // the shortcut's own task
            if !session.isFree { if how == nil { current?.added += 1 }; return }
        }
        close()
        follow()
        let settings = AppSettings.shared, came = now(), end = spokenUntil ?? came
        var loads = [0.0, 0.0, 0.0]
        getloadavg(&loads, 3)
        var new = Entry(time: end, from: phone == nil ? "mac" : "phone", by: how ?? (spokenUntil == nil ? "typed" : "voice"), lang: Language.of(text).rawValue,
                        words: Voice.wordsOrCharacters(text).count, task: fingerprint(text), model: settings.service?.model ?? settings.speedTier.model, load: (loads[0] * 10).rounded() / 10)
        new.accepted = max(0, Int((came.timeIntervalSince(end) * 1000).rounded()))
        new.droppedStarts = dropped
        dropped = 0
        number += 1
        (current, zero, stops, waitingSince) = (new, end, session.stops, nil)
        front()
        if let ahead, !Agent.shared.opened.isEmpty, end.timeIntervalSince(ahead.at) < Self.longestRequest {
            current?.openedAhead = ms(ahead.at)
            ahead.places.forEach(place)
        }
        ahead = nil
    }

    /// How it is done, if not by the AI alone.
    func chose(_ route: String) { if !isClosing { current?.route = route } }

    private static let longestRequest: TimeInterval = 60
    /// Apps and sites opened before the user had finished, or before the AI's first step.
    private var ahead: (at: Date, places: [QuickRoute])?
    func opens(_ places: [QuickRoute]) {
        guard isOn else { return }
        if current != nil, !isClosing {
            if current?.firstMove == nil { current?.firstMove = ms() }
            places.forEach(place)
        } else {
            if let old = ahead, now().timeIntervalSince(old.at) > Self.longestRequest { ahead = nil }   // for words that came to nothing
            ahead = (ahead?.at ?? now(), (ahead?.places ?? []) + places)
        }
    }
    func place(_ route: QuickRoute) {
        switch route {
        case .openApp(let name): app(name)
        case .openURL(let url): site(url)
        default: break
        }
    }

    /// Something is done on the Mac. Call what this returns when it is over.
    func move(_ name: String, _ arguments: [String: Any] = [:]) -> (_ ok: Bool) -> Void {
        guard isOn, current != nil else { return { _ in } }
        guard !Self.notMoves.contains(name) else { return { [self] _ in lastMove = now() } }
        let start = now(), id = number, i = current?.moves.count ?? 0
        if !Self.looks.contains(name), current?.firstMove == nil { current?.firstMove = ms() }
        guard i < Self.mostMoves else { return { _ in } }
        current?.moves.append(Move(name: name, at: ms()))
        if ["open_app", "activate_app"].contains(name), let app = arguments["name"] as? String { self.app(app) }
        if ["open_url", "browser_navigate"].contains(name), let raw = arguments["url"] as? String { site(URL(string: raw.contains("://") ? raw : "https://" + raw)) }
        return { [self] ok in
            lastMove = now()
            guard number == id, current?.moves.indices.contains(i) == true else { return }
            current?.moves[i].ms = Int((now().timeIntervalSince(start) * 1000).rounded())
            current?.moves[i].ok = ok
            if !Self.looks.contains(name) { front() }
        }
    }
    /// They only hold other steps, or are about what the user teaches.
    private static let notMoves: Set<String> = ["do_steps", "confirm_action", "ask_user", "set_status", ReactionLog.toolName, TeachByVoice.toolName]
    static let looks: Set<String> = ["screenshot", "wait", "ui_tree", "browser_read", "browser_tabs", "list_windows", "list_apps", "remember"]

    private func front() {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier, app.bundleIdentifier != "com.apple.loginwindow", !PasswordApps.matches(app.bundleIdentifier) else { return }
        self.app(app.localizedName ?? "")
    }
    private func app(_ name: String) {
        // A path can name a file, which is nobody's business.
        let name = name.contains("/") ? (name.hasSuffix(".app") ? ((name as NSString).lastPathComponent as NSString).deletingPathExtension : "") : name
        guard !name.isEmpty, name.count < 60, current?.apps.contains(name) == false else { return }
        current?.apps.append(name)
    }
    private func site(_ url: URL?) {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), var host = url.host()?.lowercased() else { return }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        guard current?.sites.contains(host) == false else { return }
        current?.sites.append(host)
    }

    /// Call what this returns with the first sound of the reply; for a phone, when the first part of it is ready here.
    /// Reading a reply can still be going on when the next request comes, so it belongs to the one there is now.
    func reading() -> () -> Void {
        let id = number
        return { [self] in if number == id { soundBegins() } }
    }
    private func soundBegins() {
        guard let entry = current, entry.firstSound == nil, entry.done.map({ ms() - $0 < 10_000 }) != false else { return }
        current?.firstSound = ms()
    }

    // MARK: The AI

    private struct Trace {
        var asked: Date, calls: [(began: Date, wait: Int, ended: Date?)] = []
        mutating func note(_ type: String?, at now: Date, lastMove: Date) {
            switch type {
            case "message_start":
                let since = calls.isEmpty ? asked : max(asked, lastMove, calls.last?.ended ?? asked)
                calls.append((now, max(0, Int((now.timeIntervalSince(since) * 1000).rounded())), nil))
            case "message_stop": if !calls.isEmpty { calls[calls.count - 1].ended = now }
            default: break
            }
        }
    }
    /// It may begin before the user has finished, so before there is a request, and while the one before is still being closed.
    /// `lastMove`: when the Mac was last done with something, so that the AI had the next word.
    private var trace: Trace?, early: Trace?, lastMove = Date.distantPast, dropped = 0

    func asksAI(isJoined: Bool, isEarly: Bool) {
        guard isOn else { return }
        if isEarly { early = Trace(asked: now()); return }
        if !isJoined || trace == nil { trace = Trace(asked: now()) }   // nil if what it joins belonged to a request that is over
        usesAI()
    }
    /// The question has gone out. Until then it was only a picture of the screen being taken.
    func sentToAI(isEarly: Bool = false) {
        guard isOn else { return }
        if isEarly { if early?.calls.isEmpty == true { early?.asked = now() } } else if trace?.calls.isEmpty == true { trace?.asked = now() }
    }
    func headStartCounts() {
        guard isOn else { return }
        usesAI()
        current?.headStart = true
        (trace, early) = (early, nil)
    }
    func headStartDropped() { if isOn { dropped += 1; early = nil } }
    private func usesAI() { if let route = current?.route, route != "ai", !isClosing { current?.aiTookOver = true } }

    func aiEvent(_ type: String?, isEarly: Bool = false) {
        guard isOn else { return }
        let time = now(), last = lastMove
        if isEarly { early?.note(type, at: time, lastMove: last) } else { trace?.note(type, at: time, lastMove: last) }
    }

    // MARK: The end

    private func follow() {
        guard phase == nil else { return }
        let session = Session.shared
        phase = session.$phase.dropFirst().sink { [weak self] in self?.became($0) }
        reply = session.$reply.dropFirst().sink { [weak self] text in
            guard let self, text?.isEmpty == false, current != nil, current?.firstWord == nil, !isClosing else { return }
            current?.firstWord = ms()
        }
    }

    private func became(_ phase: Phase) {
        guard current != nil else { return }
        if let since = waitingSince {
            switch phase {
            case .asking, .confirming: break
            default:
                current?.waited += Int((now().timeIntervalSince(since) * 1000).rounded())
                waitingSince = nil
                lastMove = now()   // or the AI would seem to have thought for as long
            }
        }
        switch phase {
        case .idle, .error:
            guard !isClosing else { return }
            current?.done = ms()
            if case .error = phase { current?.outcome = "failed" }
            else if Session.shared.stops != stops { current?.outcome = "stopped" }
            else if current?.moves.last?.ok == false { current?.outcome = "failed" }
            closer?.cancel()
            closer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.closing))
                if !Task.isCancelled { self?.close() }
            }
        case .asking, .confirming:
            if waitingSince == nil { waitingSince = now(); current?.questions += 1 }
        case .paused: current?.tookOver = true
        case .thinking, .acting:
            guard isClosing else { return }   // the AI found something to put right
            closer?.cancel()
            current?.done = nil
            current?.corrected = true
        case .listening: break
        }
    }

    /// Writes down the request that is over.
    func close() {
        closer?.cancel()
        guard var entry = current else { return }
        guard isOn else { return drop() }
        guard entry.done != nil else { return drop() }   // nothing came of it, so there is nothing to time
        if entry.sites.isEmpty, let page = Self.frontPage() { site(page); entry = current ?? entry }
        if entry.route == "ai" || entry.aiTookOver { entry.calls = (trace?.calls ?? []).map { call in Call(wait: call.wait, write: call.ended.map { Int(($0.timeIntervalSince(call.began) * 1000).rounded()) }) } }
        trace = nil
        drop()
        keep(entry)
    }
    private func drop() { closer?.cancel(); (current, waitingSince) = (nil, nil) }

    /// The page the browser in front shows, as far as macOS tells without asking the browser.
    static var frontPage: () -> URL? = {
        guard BarController.isInApp, let app = NSWorkspace.shared.frontmostApplication, Browser(rawValue: app.bundleIdentifier ?? "") != nil,
              let focused = AX.element(AX.app(app.processIdentifier, timeout: 0.05), kAXFocusedUIElementAttribute) else { return nil }
        return Typist.page(of: focused).url
    }

    // MARK: The file

    private func readKey() -> SymmetricKey? {
        if key == nil { do { key = try secret.read(); problem = nil } catch { problem = "The timing log's key isn't available, so nothing is kept." } }
        return key
    }

    private func fingerprint(_ text: String) -> String {
        guard !text.isEmpty, let key = readKey() else { return "" }
        return HMAC<SHA256>.authenticationCode(for: Data(Routine.words(text).utf8), using: key).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func seal(_ entry: Entry, _ key: SymmetricKey) -> Data? {
        guard let json = try? JSONEncoder().encode(entry), let sealed = try? AES.GCM.seal(json, using: key).combined else { return nil }
        return Data((sealed.base64EncodedString() + "\n").utf8)
    }

    private var tidied: Date?
    private func keep(_ entry: Entry) {
        if tidied.map({ now().timeIntervalSince($0) > 24 * 3600 }) ?? false { tidy() }
        guard let key = readKey(), let line = Self.seal(entry, key) else { return }
        do {
            if !FileManager.default.fileExists(atPath: file.path) { try write(Data()) }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
            problem = nil
        } catch { problem = "The timing log couldn't be written." }
        objectWillChange.send()
    }

    private func write(_ data: Data) throws {
        let folder = file.deletingLastPathComponent(), new = file.appendingPathExtension("new")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: new.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        _ = try FileManager.default.replaceItemAt(file, withItemAt: new)
        var file = file, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }

    /// Everything kept so far, the oldest first. Damaged lines are left out.
    func entries() -> [Entry] {
        guard let data = try? Data(contentsOf: file), let key = readKey() else { return [] }
        return data.split(separator: 10).compactMap { line in
            guard let sealed = Data(base64Encoded: Data(line)), let box = try? AES.GCM.SealedBox(combined: sealed), let json = try? AES.GCM.open(box, using: key) else { return nil }
            return try? JSONDecoder().decode(Entry.self, from: json)
        }
    }

    /// At launch, once a day and when the user keeps less: what is too old goes.
    func tidy() {
        tidied = now()
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let all = entries(), first = now() - Double(AppSettings.shared.timingLogDays) * 24 * 3600, kept = all.filter { $0.time > first }.suffix(Self.most)
        guard kept.count < all.count, let key = readKey() else { return }
        do { try write(kept.compactMap { Self.seal($0, key) }.reduce(Data(), +)) } catch { problem = "The timing log couldn't be written." }
        objectWillChange.send()
    }

    func deleteAll() {
        drop()
        (trace, early, ahead, dropped, problem) = (nil, nil, nil, 0, nil)
        try? FileManager.default.removeItem(at: file)
        secret.delete()
        key = nil
        objectWillChange.send()
    }

    // MARK: What it shows

    struct Summary: Codable, Equatable {
        var tasks = 0, withoutAI = 0, repeated = 0
        /// Typical ones in milliseconds, without the time it waited for the user.
        var untilDone: Int?, untilDoneWithoutAI: Int?, untilDoneWithAI: Int?, untilAccepted: Int?, untilFirstMove: Int?, ofAI: Int?, aiCalls: Double?
    }
    static func summary(_ all: [Entry]) -> Summary {
        func median(_ values: [Int]) -> Int? { values.isEmpty ? nil : values.sorted()[values.count / 2] }
        let done = all.filter { $0.outcome == "done" }, with = done.filter { !$0.calls.isEmpty }, without = done.filter { $0.route != "ai" && !$0.aiTookOver }
        func total(_ entries: [Entry]) -> Int? { median(entries.compactMap { entry in entry.done.map { max(0, $0 - entry.waited) } }) }
        var seen: Set<String> = []
        return Summary(tasks: all.count, withoutAI: all.count { $0.route != "ai" && !$0.aiTookOver }, repeated: all.count { !$0.task.isEmpty && !seen.insert($0.task).inserted },
                       untilDone: total(done), untilDoneWithoutAI: total(without), untilDoneWithAI: total(with), untilAccepted: median(done.filter { $0.by == "voice" }.map(\.accepted)),
                       untilFirstMove: median(done.compactMap(\.firstMove)), ofAI: median(with.map { $0.calls.reduce(0) { $0 + $1.wait + ($1.write ?? 0) } }),
                       aiCalls: with.isEmpty ? nil : (Double(with.reduce(0) { $0 + $1.calls.count }) / Double(with.count) * 10).rounded() / 10)
    }

    private struct Export: Encodable {
        let kind = "timing-log", format = 1, exported: Date, about: [String], summary: Summary, tasks: [Entry]
    }
    /// A readable file. The fingerprints become plain numbers, so that nothing in it depends on the key.
    func export() throws -> Data {
        var numbers: [String: Int] = [:]
        let tasks = entries().map { entry in
            var entry = entry
            if !entry.task.isEmpty {
                let number = numbers[entry.task] ?? numbers.count + 1
                numbers[entry.task] = number
                entry.task = "T\(number)"
            }
            return entry
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Export(exported: now(), about: Self.about, summary: Self.summary(tasks), tasks: tasks))
    }
    static let about = [
        "Times are in milliseconds after `time`, which is when you stopped talking, or sent what you typed. A minus means before that.",
        "`task`: the same words have the same number. The words themselves are never kept.",
        "`accepted`: the pause and understanding the words. For a phone, the way over the network isn't in it.",
        "`openedAhead`, `firstMove`, `firstWord`, `firstSound`, `done`: when the first app opened while you still talked, the first step, the first words of the reply, its first sound (for a phone, when it was ready on the Mac) and the end.",
        "`calls`: each answer of the AI, with the wait until it began and the time it took to write. Steps can already run while it writes, so the parts can add up to more than the whole.",
        "`by`: voice, typed, scheduled or settings. `route`: ai, built-in command, saved routine, task shortcut or scheduled. `aiTookOver`: it didn't work without the AI.",
        "`waited`: how long it waited for you. `load`: how busy the Mac was.",
    ]
}
