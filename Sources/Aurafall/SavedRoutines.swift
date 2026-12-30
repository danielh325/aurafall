import AppKit
import CryptoKit

/// A routine as it is kept: "words", "steps", "say" and perhaps "front" as ever, since then also "phrase" and "request". Earlier versions can read it too.
struct SavedRoutine: Equatable, Identifiable {
    var fields: [String: String]

    /// What it is looked up by. No two have the same.
    var words: String { fields["words"] ?? "" }
    var id: String { words }
    /// As the user said or wrote it. Older ones only have the plain words.
    var phrase: String { fields["phrase"] ?? words }
    /// What to ask the AI for to get new steps: the request they were made for, if it is known.
    var request: String { fields["request"] ?? phrase }
    var front: String? { fields["front"] }

    func routine(for request: String) -> Routine? {
        guard let json = fields["steps"], let say = fields["say"],
              let steps = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else { return nil }
        return Routine(request: request, steps: steps, say: say, source: fields["request"])
    }

    /// nil unless the steps may be repeated.
    @MainActor static func fields(_ routine: Routine, front: String?) -> [String: String]? {
        guard routine.isSafe, let json = try? JSONSerialization.data(withJSONObject: routine.steps) else { return nil }
        var fields = ["words": Routine.words(routine.request), "phrase": trimmed(routine.request), "request": trimmed(routine.source), "steps": String(decoding: json, as: UTF8.self), "say": routine.say]
        if routine.dependsOnFront {
            guard let front, !PasswordApps.matches(front), front != Bundle.main.bundleIdentifier else { return nil }
            fields["front"] = front
        }
        return fields
    }

    static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// The requests that are repeated without the AI. The one used or saved last is at the end, so the first one goes when there are too many. Encrypted, on this Mac only.
@MainActor
final class SavedRoutines: ObservableObject {
    static let shared = own
    static let key = "routines", limit = 500

    @Published private(set) var all: [SavedRoutine] { didSet { if all != oldValue { vault == nil ? defaults.set(all.map(\.fields), forKey: Self.key) : keepSoon() } } }
    @Published private(set) var problem: String?

    func with(_ words: String) -> SavedRoutine? { words.isEmpty ? nil : all.first { $0.words == words } }

    /// Checked against today's rules, as it may have been saved under older ones.
    func replay(_ request: String) -> Routine? {
        guard let saved = with(Routine.words(request)), let routine = saved.routine(for: request), routine.isSafe else { return nil }
        if routine.dependsOnFront {
            guard let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, !PasswordApps.matches(front), saved.front == front else { return nil }
        }
        return routine
    }

    func learn(_ routine: Routine, front: String? = nil) {
        guard var fields = SavedRoutine.fields(routine, front: front), let words = fields["words"], !words.isEmpty else { return }
        if let phrase = with(words)?.fields["phrase"] { fields["phrase"] = phrase }   // the user may have written it their way
        all = (all.filter { $0.words != words } + [SavedRoutine(fields: fields)]).suffix(Self.limit)
    }

    /// It has just worked again.
    func used(_ request: String) {
        guard var saved = with(Routine.words(request)) else { return }
        if saved.fields["request"] == nil { saved.fields["request"] = SavedRoutine.trimmed(request) }   // an older one, which only knew the words
        all = all.filter { $0.words != saved.words } + [saved]
    }

    /// What the AI has to know when it does a request the user has given a phrase of their own, such as "morning setup".
    func meaning(of request: String) -> String? {
        source(of: request).map { "[By this the user means: \($0)]" }
    }
    /// The request behind such a phrase.
    func source(of request: String) -> String? {
        guard let saved = with(Routine.words(request)), let source = saved.fields["request"], Routine.words(source) != saved.words else { return nil }
        return source
    }

    func forget(_ words: String) { all.removeAll { $0.words == words } }
    func forgetAll() { all = [] }

    // MARK: Where they are kept

    private let defaults: UserDefaults
    /// The sealed file. Tests, and what was there before it, use the settings.
    struct Vault { let file: URL, secret: ReactionLog.Secret }
    private let vault: Vault?
    private var isRead = true, writing: Task<Void, Never>?

    init(defaults: UserDefaults = .app, vault: Vault? = nil) {
        (self.defaults, self.vault) = (defaults, vault)
        all = (defaults.array(forKey: Self.key) as? [[String: String]] ?? []).map(SavedRoutine.init)
        if let vault {
            do {
                if let kept = try Self.read(vault) { all = kept }
                else if !all.isEmpty { try Self.write(all, vault) }   // from the version before, which kept them in the open
                if try Self.read(vault) == all { defaults.removeObject(forKey: Self.key) }
            } catch { (isRead, problem) = (false, "The saved routines can't be read. New ones aren't kept until they can.") }
        }
    }
    private static var own: SavedRoutines {
        guard Bundle.main.bundleIdentifier != nil else { return SavedRoutines() }
        let folder = Agent.workDir.deletingLastPathComponent().appendingPathComponent(AppName.current)
        return SavedRoutines(vault: Vault(file: folder.appendingPathComponent("routines.sealed"), secret: ReactionLog.Keychain("routines")))
    }

    private static func read(_ vault: Vault) throws -> [SavedRoutine]? {
        guard FileManager.default.fileExists(atPath: vault.file.path) else { return nil }
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: Data(contentsOf: vault.file)), using: vault.secret.read())
        return try JSONDecoder().decode([[String: String]].self, from: plain).map(SavedRoutine.init)
    }
    private static func write(_ all: [SavedRoutine], _ vault: Vault) throws {
        guard let sealed = try AES.GCM.seal(JSONEncoder().encode(all.map(\.fields)), using: vault.secret.read()).combined else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: vault.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sealed.write(to: vault.file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: vault.file.path)
    }
    /// Not in the way of what is being done. The app also does it when it quits.
    private func keepSoon() {
        writing?.cancel()
        writing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.5))
            if !Task.isCancelled { self?.keep() }
        }
    }
    func keep() {
        guard let vault, writing != nil else { return }
        writing?.cancel()
        writing = nil
        guard isRead else { return }   // never over ones that only couldn't be read just now
        do { try Self.write(all, vault); problem = nil } catch { problem = "The saved routines couldn't be written." }
    }

    private struct Export: Encodable {
        struct One: Encodable { let when: String, request: String, onlyIn: String?, moves: String, steps: String, reply: String }
        let kind = "aurafall-routines", format = 1, exported: Date, routines: [One]
    }
    /// To read, not to import: steps from elsewhere would be carried out without anybody having seen them work.
    func export() throws -> Data {
        let encoder = JSONEncoder()
        (encoder.outputFormatting, encoder.dateEncodingStrategy) = ([.prettyPrinted, .sortedKeys, .withoutEscapingSlashes], .iso8601)
        return try encoder.encode(Export(exported: Date(), routines: all.reversed().map { .init(when: $0.phrase, request: $0.request, onlyIn: $0.front, moves: $0.summary(), steps: $0.fields["steps"] ?? "", reply: $0.fields["say"] ?? "") }))
    }

    // MARK: Changed by the user

    static let isGone = "This routine has changed in the meantime."

    /// Why it can't have this phrase; nil if it can.
    func problem(_ phrase: String, for saved: SavedRoutine) -> String? {
        let words = Routine.words(phrase)
        if words.isEmpty { return "Write what you want to say." }
        if words == saved.words { return nil }
        if let other = with(words) { return "“\(other.phrase)” already does something else." }
        if Routine.isPointing(phrase) { return "Leave out words like “this” or “again”. They mean something else every time." }
        guard saved.routine(for: phrase, from: saved.request)?.isSafe == true else { return "These steps need their old phrase. Relearn them, then change it." }
        return nil
    }

    /// Gives it another phrase, with the same steps and in the same place. Returns what is wrong, if anything.
    func rename(_ saved: SavedRoutine, to phrase: String) -> String? {
        guard let i = all.firstIndex(of: saved) else { return Self.isGone }
        if let problem = problem(phrase, for: saved) { return problem }
        var new = saved
        new.fields["phrase"] = SavedRoutine.trimmed(phrase)
        let words = Routine.words(phrase)
        if words != saved.words { (new.fields["request"], new.fields["words"]) = (saved.request, words) }
        all[i] = new
        return nil
    }

    /// Puts new steps under the same phrase, unless it isn't the same routine any more. Returns what is wrong, if anything.
    func replace(_ saved: SavedRoutine, with new: Routine, front: String?) -> String? {
        guard all.contains(saved) else { return Self.isGone }
        guard var fields = SavedRoutine.fields(Routine(request: saved.phrase, steps: new.steps, say: new.say, source: new.request), front: front) else { return "The new steps can't be repeated safely." }
        fields["words"] = saved.words
        all = all.filter { $0 != saved } + [SavedRoutine(fields: fields)]
        return nil
    }
}

private extension SavedRoutine {
    func routine(for phrase: String, from source: String) -> Routine? {
        routine(for: phrase).map { Routine(request: phrase, steps: $0.steps, say: $0.say, source: source) }
    }
}

extension Routine {
    /// Who else answers to these words, before any routine does.
    @MainActor static func precedence(over phrase: String) -> String? {
        if let number = TaskShortcut.number(in: phrase) { return "“\(phrase)” starts shortcut \(number) instead." }
        func quick(inBrowser: Bool) -> Bool { QuickRoute.chain(phrase, inBrowser: inBrowser, lastScroll: inBrowser ? 1 : nil, appNamed: AppControl.installedName) != nil }
        let always = Voice.isStopCommand(phrase) || Voice.isGoodbye(phrase) || Unlock.rest(of: phrase) != nil || LiveGuide.question(phrase) != nil || quick(inBrowser: false)
        if always { return "\(AppName.current) has a built-in command for this, which goes first." }
        if quick(inBrowser: true) { return "In a browser, \(AppName.current) has a built-in command for this, which goes first." }
        if Teaching.isCorrection(phrase) { return "After a reply, this counts as a comment on it." }
        if ReactionLog.shared.knowsBetter(phrase) { return "You corrected this request before, so the AI does it each time." }
        return nil
    }

    /// What it does, in a few words, from the steps alone.
    @MainActor func summary(limit: Int? = nil) -> String {
        var parts = QuickRoute.openings(in: source, appNamed: AppControl.installedName).compactMap(\.place).map { "opens \($0)" }
        for step in steps {
            guard let part = Self.describe(step["tool"] as? String ?? "", step["args"] as? [String: Any] ?? [:]), parts.last?.lowercased() != part.lowercased() else { continue }
            parts.append(part)
        }
        guard !parts.isEmpty else { return "Nothing it can show" }
        if let limit, parts.count > limit { parts = parts.prefix(limit - 1) + ["\(parts.count - limit + 1) more steps"] }
        let text = parts.count > 1 ? parts.dropLast().joined(separator: ", ") + " and " + parts.last! : parts[0]
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private static func describe(_ tool: String, _ args: [String: Any]) -> String? {
        func s(_ key: String) -> String? { (args[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        func app(_ name: String) -> String {
            if name.contains("/") { return (name as NSString).lastPathComponent }
            guard name.split(separator: ".").count > 2, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) else { return name }
            return url.deletingPathExtension().lastPathComponent
        }
        switch tool {
        case "open_app", "activate_app": return "opens \((s("name") ?? s("app")).map(app) ?? "an app")"
        case "open_url", "browser_navigate":
            let page = s("url").map { address in URL(string: address).flatMap { url in url.host().map { $0 + (url.port.map { ":\($0)" } ?? "") } } ?? address } ?? "the saved page"
            return "opens \(page)" + (s("browser").map { " in \(Browser.pick(requested: $0, frontmost: nil, running: [])?.name ?? app($0))" } ?? "")
        case "window_action":
            let window = s("app").map(app) ?? "the window"
            let how = ["focus": "goes to \(window)", "next_window": "goes to the next window", "minimize": "minimizes \(window)", "restore": "brings back \(window)", "close": "closes \(window)", "fullscreen": "makes \(window) full screen", "maximize": "makes \(window) fill the screen",
                       "tile_left": "puts \(window) on the left", "tile_right": "puts \(window) on the right", "tile_top": "puts \(window) at the top", "tile_bottom": "puts \(window) at the bottom"]
            return s("action").flatMap { how[$0] } ?? "arranges \(window)"
        case "press_keys": return "presses \(s("keys") ?? "a key")"
        case "type_text":
            let text = (s("text") ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
            return "types “\(text.count > 40 ? text.prefix(39) + "…" : text)”" + (s("text")?.last?.isNewline == true ? " and presses return" : "")
        default: return nil   // waiting and the label in the bar
        }
    }
}
