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
    /// How many parts of the phrase are different each time, see `Blanks`.
    var blanks: Int { Int(fields["blanks"] ?? "") ?? 0 }
    var uses: Int { Int(fields["uses"] ?? "") ?? 0 }
    var lastUsed: Date? { fields["used"].flatMap(Double.init).map(Date.init(timeIntervalSince1970:)) }
    /// When the steps were last known to be how the user wants it. A rule taught after that goes first.
    var learned: Date? { fields["learned"].flatMap(Double.init).map(Date.init(timeIntervalSince1970:)) }
    /// The user has given it its phrase, so it never makes room for another.
    var isOwn: Bool { fields["own"] != nil }
    /// How much it is worth keeping: how often it was used, and what was long ago counts less.
    func worth(at now: Date) -> Double { Double(uses + 1) * pow(0.5, now.timeIntervalSince(lastUsed ?? learned ?? .distantPast) / (30 * 24 * 3600)) }
    /// "text {name} on Instagram {text}"
    var shown: String { shown(phrase) }
    func shown(_ phrase: String) -> String {
        guard blanks > 0 else { return phrase }
        let names = Blanks.names(blanks, in: steps)
        return names.enumerated().reduce(phrase) { $0.replacingOccurrences(of: "{\($1.offset + 1)}", with: "{\($1.element)}") }
    }
    /// What the user has written that way, as it is kept.
    func written(_ shown: String) -> String {
        guard blanks > 0 else { return shown }
        return Blanks.names(blanks, in: steps).enumerated().reduce(shown) { $0.replacingOccurrences(of: "{\($1.element)}", with: "{\($1.offset + 1)}", options: .caseInsensitive) }
    }
    var steps: [[String: Any]] { fields["steps"].flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [[String: Any]] } ?? [] }
    static func key(_ phrase: String) -> String { Blanks.count(in: phrase) > 0 ? SpokenWords(phrase).plain.joined(separator: " ") : Routine.words(phrase) }
    /// Other things the user has said for the very same steps. They do the same.
    var others: [String] {
        get { fields["others"].flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? [] }
        set { fields["others"] = newValue.isEmpty ? nil : (try? JSONEncoder().encode(newValue)).map { String(decoding: $0, as: UTF8.self) } }
    }
    static let mostOthers = 12

    /// The same steps, for what is opened besides them too, in the same place and answered in the same language.
    @MainActor func doesSame(as other: SavedRoutine) -> Bool {
        guard front == other.front, blanks == other.blanks, let mine = routine(for: phrase), let its = other.routine(for: other.phrase), Language.of(phrase) == Language.of(other.phrase) else { return false }
        return NSArray(array: mine.steps).isEqual(to: its.steps) && mine.summary() == its.summary()
    }

    func routine(for request: String, _ values: [Int: String] = [:]) -> Routine? {
        guard let json = fields["steps"], let say = fields["say"],
              let steps = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else { return nil }
        guard !values.isEmpty else { return Routine(request: request, steps: steps, say: say, source: fields["request"]) }
        return Routine(request: request, steps: Blanks.fill(steps, values), say: Blanks.fill(say, values), source: fields["request"].map { Blanks.fill($0, values) })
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

/// The requests that are repeated without the AI. The one used or saved last is at the end. Encrypted, on this Mac only.
@MainActor
final class SavedRoutines: ObservableObject {
    static let shared = own
    static let key = "routines", limit = 1_000

    @Published private(set) var all: [SavedRoutine] { didSet { if all != oldValue { index(); vault == nil ? defaults.set(all.map(\.fields), forKey: Self.key) : keepSoon() } } }
    @Published private(set) var problem: String?
    var now: () -> Date = { Date() }   // tests change it

    // MARK: Finding one

    /// Whose words are whose, also the other ones. Asked while the user is still talking, so it is worked out only when something changes.
    private var places: [String: Int] = [:]
    /// Those with blanks, first by what they are about, "instagram", and then by their exact words. A request that names no app or site looks through all of them.
    private struct Wording { let words: [String], routine: Int; var fixed: Int { words.count { Blanks.blank($0) == nil } } }
    private var byPlace: [String: [Wording]] = [:], wordings: [Wording] = []
    /// Each one taken apart, once. With a thousand of them, reading all again for every change would be felt.
    private struct Known {
        let saved: SavedRoutine, routine: Routine?, example: Blanks.Example?, wordings: [[String]]
        /// Which tools it uses, in order. Only those with the same can be the same thing with something else in it.
        let shape: String
        init(_ saved: SavedRoutine) {
            self.saved = saved
            routine = saved.routine(for: saved.phrase)
            example = routine.map { .init(phrase: saved.phrase, steps: $0.steps, say: $0.say) }
            wordings = saved.blanks > 0 ? ([saved.phrase] + saved.others).map { SpokenWords($0).plain } : []
            shape = SavedRoutines.shape(routine?.steps ?? [])
        }
    }
    private var known: [String: Known] = [:]
    nonisolated private static func shape(_ steps: [[String: Any]]) -> String {
        steps.map { step in "\(step["tool"] as? String ?? "?")" + (((step["args"] as? [String: Any])?["steps"] as? [[String: Any]]).map { "(\(shape($0)))" } ?? "") }.joined(separator: " ")
    }
    private func index() {
        (places, byPlace, wordings) = ([:], [:], [])
        let before = known
        known = [:]
        for (i, saved) in all.enumerated() {
            known[saved.words] = before[saved.words].flatMap { $0.saved == saved ? $0 : nil } ?? Known(saved)
            for other in saved.others where saved.blanks == 0 { places[Routine.words(other)] = i }
            guard saved.blanks > 0 else { continue }
            let about = SpokenWords(saved.fields["about"] ?? "").plain
            for words in known[saved.words]?.wordings ?? [] {
                let wording = Wording(words: words, routine: i)
                wordings.append(wording)
                for word in Set(about) where wording.words.contains(word) { byPlace[word, default: []].append(wording) }
            }
        }
        for (i, saved) in all.enumerated() { places[saved.words] = i }   // its own come first
    }

    func with(_ words: String) -> SavedRoutine? { words.isEmpty ? nil : places[words].map { all[$0] } }

    /// The one for this request and what was said in its blanks. Nil too if two fit equally well.
    func find(_ request: String) -> (saved: SavedRoutine, values: [Int: String])? {
        if let saved = with(Routine.words(request)) { return saved.blanks == 0 ? (saved, [:]) : nil }
        guard !wordings.isEmpty else { return nil }
        let said = SpokenWords(request)
        func best(_ among: [Wording]) -> [(Wording, [Int: String])] {
            let fits = among.compactMap { one -> (Wording, [Int: String])? in
                // "…see you please": is that part of the message? The AI can tell.
                if said.hasMore, one.words.last.flatMap(Blanks.blank) != nil, known[all[one.routine].words]?.routine?.sends == true { return nil }
                return Blanks.values(one.words, in: said).map { (one, $0) }
            }, most = fits.map(\.0.fixed).max()
            return fits.filter { $0.0.fixed == most }
        }
        let near = Set(said.plain).flatMap { byPlace[$0] ?? [] }
        var found = best(near)
        if found.isEmpty { found = best(wordings) }
        guard let first = found.first, found.allSatisfy({ $0.0.routine == first.0.routine && $0.1 == first.1 }) else { return nil }
        return (all[first.0.routine], first.1)
    }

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
        index()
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
        struct One: Encodable { let about: String, when: [String], onlyIn: String?, moves: [String], steps: String, reply: String, uses: Int, lastUsed: Date? }
        let kind = "aurafall-routines", format = 1, exported: Date, routines: [One]
    }
    /// To read, not to import: steps from elsewhere would be carried out without anybody having seen them work.
    func export() throws -> Data {
        let encoder = JSONEncoder()
        (encoder.outputFormatting, encoder.dateEncodingStrategy) = ([.prettyPrinted, .sortedKeys, .withoutEscapingSlashes], .iso8601)
        return try encoder.encode(Export(exported: now(), routines: ranked.map { saved in
            .init(about: saved.fields["about"] ?? "", when: ([saved.phrase] + saved.others).map(saved.shown), onlyIn: saved.front, moves: saved.moves(), steps: saved.shown(saved.fields["steps"] ?? ""), reply: saved.shown(saved.fields["say"] ?? ""), uses: saved.uses, lastUsed: saved.lastUsed)
        }))
    }

    /// The most useful first.
    var ranked: [SavedRoutine] { let now = now(); return all.enumerated().map { ($1.worth(at: now), $0, $1) }.sorted { ($0.0, $0.1) > ($1.0, $1.1) }.map(\.2) }

    // MARK: Using and learning

    /// Checked against today's rules, as it may have been saved under older ones.
    func replay(_ request: String) -> Routine? {
        guard let (saved, values) = find(request), let routine = saved.routine(for: request, values), routine.isSafe, !isOutdated(saved, routine) else { return nil }
        if routine.dependsOnFront {
            guard let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, !PasswordApps.matches(front), saved.front == front else { return nil }
        }
        return routine
    }

    /// What was taught about the same thing since counts more. Then the AI does it once more, the new way, and that is learned.
    private func isOutdated(_ saved: SavedRoutine, _ routine: Routine) -> Bool {
        guard let learned = saved.learned else { return false }
        return TeachRules.shared.matches(.act, routine.source).contains { $0.isAbout && !$0.rule.isPaused && $0.rule.changed > learned }
    }

    /// What the AI has just done and this has kept, in case the user says that it was wrong.
    private(set) var lastLearned: (request: String, at: Date)?

    /// Whether it was kept.
    @discardableResult func learn(_ routine: Routine, front: String? = nil) -> Bool {
        guard var fields = SavedRoutine.fields(routine, front: front), let words = fields["words"], !words.isEmpty else { return false }
        let stamp = String(now().timeIntervalSince1970)
        lastLearned = (routine.request, Date())
        (fields["learned"], fields["about"]) = (stamp, routine.about)
        // One more of a kind that is known already, or the second of a kind, which shows what changes from one to the next.
        let new = Blanks.Example(phrase: fields["phrase"]!, steps: routine.steps, say: routine.say)
        let shape = Self.shape(routine.steps)
        for (i, saved) in all.enumerated().reversed() where saved.front == fields["front"] {
            guard let known = self.known[saved.words], known.shape == shape, let old = known.example else { continue }
            if saved.blanks > 0 {
                guard let other = Blanks.other(old, new) else { continue }
                var same = saved, left = all
                same.fields["learned"] = stamp
                same.fields["failures"] = nil
                same.add(other)
                left.remove(at: i)
                all = left.filter { $0.words != words } + [same]
                return true
            }
            // Only what both were asked for in the words they were learned with; a phrase the user has made up stands for one thing.
            guard saved.words != words, saved.request == saved.phrase, routine.source == routine.request,
                  let (common, other) = Blanks.common(old, new) else { continue }
            guard let json = try? JSONSerialization.data(withJSONObject: common.steps) else { continue }
            var merged = saved
            merged.fields.merge(["phrase": common.phrase, "request": common.phrase, "words": SavedRoutine.key(common.phrase), "steps": String(decoding: json, as: UTF8.self), "say": common.say,
                                 "blanks": "\(Blanks.count(in: common.phrase))", "learned": stamp, "about": routine.about]) { $1 }
            merged.others = []   // they were for the one it was made with
            merged.add(other)
            var left = all.filter { $0.words != words && $0.words != merged.words }
            left.removeAll { $0.words == saved.words }
            all = left + [merged]
            return true
        }
        // It is done in another way now, so what was known for these words no longer holds.
        if let known = find(routine.request), known.saved.blanks > 0 { all.removeAll { $0.words == known.saved.words } }
        if let old = all.first(where: { $0.words == words }) {
            if let phrase = old.fields["phrase"] { fields["phrase"] = phrase }   // the user may have written it their way
            for kept in ["others", "uses", "used", "own"] { fields[kept] = old.fields[kept] }
        }
        var one = SavedRoutine(fields: fields), left = all.filter { $0.words != words }
        for i in left.indices { left[i].others.removeAll { Routine.words($0) == words } }   // it does something else now
        if let twin = left.last(where: { known[$0.words].map { $0.shape == shape && NSArray(array: $0.example?.steps ?? []).isEqual(to: routine.steps) } == true && $0.doesSame(as: one) }) {   // the user only said it in other words
            left.removeAll { $0.words == twin.words }
            one = Self.joined(twin, one)
            one.fields["learned"] = stamp
        }
        if left.count >= Self.limit {   // the least useful one makes room, but none the user has named
            let now = now()
            if let least = left.enumerated().filter({ !$1.isOwn }).min(by: { $0.element.worth(at: now) < $1.element.worth(at: now) })?.offset { left.remove(at: least) } else { return false }
        }
        all = left + [one]
        return true
    }

    private static func joined(_ kept: SavedRoutine, _ new: SavedRoutine) -> SavedRoutine {
        var kept = kept
        kept.others = Array((kept.others + [new.phrase] + new.others).suffix(SavedRoutine.mostOthers))
        return kept
    }

    /// At launch: words are counted as they are now, and what does the same becomes one.
    func tidy() {
        var latest: [SavedRoutine] = [], tidied: [SavedRoutine] = []
        for var saved in all {
            if saved.fields["learned"] == nil { saved.fields["learned"] = String(now().timeIntervalSince1970) }
            if let routine = saved.routine(for: saved.phrase) {
                if saved.fields["about"] == nil { saved.fields["about"] = routine.about }
                if saved.front != nil, !routine.dependsOnFront { saved.fields["front"] = nil }   // earlier, an address only counted in the app it was asked for in
            }
            let words = SavedRoutine.key(saved.phrase)
            if !words.isEmpty, words != saved.words {
                if saved.fields["phrase"] == nil { saved.fields["phrase"] = words }
                saved.fields["words"] = words
            }
            latest.removeAll { $0.words == saved.words }   // the later one is what it does now
            latest.append(saved)
        }
        for saved in latest {
            if let i = tidied.firstIndex(where: { $0.doesSame(as: saved) }) { tidied[i] = Self.joined(tidied[i], saved) } else { tidied.append(saved) }
        }
        all = tidied
    }

    /// It has just worked again.
    func used(_ request: String) {
        let words = Routine.words(request)
        guard var saved = find(request)?.saved else { return }
        (saved.fields["uses"], saved.fields["used"], saved.fields["failures"]) = (String(saved.uses + 1), String(now().timeIntervalSince1970), nil)
        if saved.fields["request"] == nil, saved.words == words { saved.fields["request"] = SavedRoutine.trimmed(request) }   // an older one, which only knew the words
        all = all.filter { $0.words != saved.words } + [saved]
    }

    /// A step no longer worked. That can happen once, but after the second time in a row it is learned afresh.
    func failed(_ request: String) {
        guard let saved = find(request)?.saved, let i = all.firstIndex(of: saved) else { return }
        if saved.fields["failures"] != nil { all.remove(at: i) } else { all[i].fields["failures"] = "1" }
    }

    /// What the AI has to know when it does a request the user has given a phrase of their own, such as "morning setup".
    func meaning(of request: String) -> String? {
        source(of: request).map { "[By this the user means: \($0)]" }
    }
    /// The request behind such a phrase.
    func source(of request: String) -> String? {
        guard let (saved, values) = find(request), let source = saved.fields["request"].map({ Blanks.fill($0, values) }), Routine.words(source) != Routine.words(request) else { return nil }
        // Said in another way that was learned, not given to it by the user: the words speak for themselves.
        return saved.blanks > 0 && !saved.isOwn ? nil : source
    }

    func forget(_ words: String) { all.removeAll { $0.words == words } }
    func forgetWording(_ words: String) {
        if all.contains(where: { $0.words == words }) { return forget(words) }
        if places[words] == nil, let saved = find(words)?.saved { return forget(saved.words) }   // one with blanks got it wrong
        all = all.map { var saved = $0; saved.others.removeAll { Routine.words($0) == words }; return saved }
    }
    func forgetOther(_ phrase: String, of saved: SavedRoutine) { all = all.map { var one = $0; if one.words == saved.words { one.others.removeAll { $0 == phrase } }; return one } }
    func forgetAll() { all = [] }

    // MARK: Changed by the user

    static let isGone = "This routine has changed in the meantime."

    /// Why it can't have this phrase; nil if it can.
    func problem(_ phrase: String, for saved: SavedRoutine) -> String? {
        let words = SavedRoutine.key(phrase)
        if words.isEmpty { return "Write what you want to say." }
        if saved.blanks > 0 {
            guard Set(SpokenWords(phrase).plain.compactMap(Blanks.blank)) == Set(1...saved.blanks), SpokenWords(phrase).plain.count { Blanks.blank($0) != nil } == saved.blanks else { return "Keep each part in { } once. That is what changes." }
            let all = SpokenWords(phrase).plain
            if zip(all, all.dropFirst()).contains(where: { Blanks.blank($0) != nil && Blanks.blank($1) != nil }) || all.count - saved.blanks < 2 { return "Put a word between the parts in { }, or it isn't clear where one ends." }
        } else if Blanks.count(in: phrase) > 0 { return "Leave out { }. Those are for parts that change." }
        if words == saved.words { return nil }
        if let other = with(words), other.words != saved.words { return "“\(other.phrase)” already does something else." }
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
        let words = SavedRoutine.key(phrase)
        if words != saved.words { (new.fields["request"], new.fields["words"]) = (saved.request, words) }
        new.fields["own"] = "1"
        new.others.removeAll { SavedRoutine.key($0) == words }
        all[i] = new
        return nil
    }

    /// Puts new steps under the same phrase, unless it isn't the same routine any more. Returns what is wrong, if anything.
    func replace(_ saved: SavedRoutine, with new: Routine, front: String?) -> String? {
        guard all.contains(saved) else { return Self.isGone }
        guard var fields = SavedRoutine.fields(Routine(request: saved.phrase, steps: new.steps, say: new.say, source: new.request), front: front) else { return "The new steps can't be repeated safely." }
        fields["words"] = saved.words
        (fields["learned"], fields["about"]) = (String(now().timeIntervalSince1970), new.about)
        for kept in ["others", "uses", "used", "own"] { fields[kept] = saved.fields[kept] }
        all = all.filter { $0 != saved } + [SavedRoutine(fields: fields)]
        return nil
    }
}

private extension SavedRoutine {
    mutating func add(_ other: String) {
        let key = Self.key(other)
        guard key != words, !others.contains(where: { Self.key($0) == key }) else { return }
        others = Array((others + [other]).suffix(Self.mostOthers))
    }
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
    @MainActor func summary(limit: Int? = nil, in language: Language = .en) -> String {
        let zh = language.isChinese
        var parts = QuickRoute.openings(in: source, appNamed: AppControl.installedName).compactMap(\.place).map { zh ? "打开 \($0)" : "opens \($0)" }
        for step in steps {
            guard let part = (zh ? Self.describeInChinese : Self.describe)(step["tool"] as? String ?? "", step["args"] as? [String: Any] ?? [:]), parts.last?.lowercased() != part.lowercased() else { continue }
            parts.append(part)
        }
        guard !parts.isEmpty else { return zh ? "没有可显示的内容" : "Nothing it can show" }
        if zh {
            if let limit, parts.count > limit { parts = parts.prefix(limit - 1) + ["还有 \(parts.count - limit + 1) 步"] }
            return parts.joined(separator: "，")
        }
        if let limit, parts.count > limit { parts = parts.prefix(limit - 1) + ["\(parts.count - limit + 1) more steps"] }
        let text = parts.count > 1 ? parts.dropLast().joined(separator: ", ") + " and " + parts.last! : parts[0]
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// For the settings: what it does, one after the other, with what has to be true before it goes on.
    @MainActor func moves(in language: Language = .en) -> [String] {
        let zh = language.isChinese
        var moves = QuickRoute.openings(in: source, appNamed: AppControl.installedName).compactMap(\.placeName).map { zh ? "打开 \($0)" : "Opens \($0)" }
        for step in steps {
            let tool = step["tool"] as? String ?? "", args = step["args"] as? [String: Any] ?? [:]
            if tool == Self.confirming {
                moves.append(zh ? "检查聊天对象是否正确" : "Checks that the right chat is open")
                for step in args["steps"] as? [[String: Any]] ?? [] where step["tool"] as? String == "type_text" {
                    guard let part = (zh ? Self.describeInChinese : Self.describe)("type_text", step["args"] as? [String: Any] ?? [:]) else { continue }
                    moves.append(part.prefix(1).uppercased() + part.dropFirst())
                }
                moves.append(zh ? "发送，并按“确认”设置询问" : "Sends it, after asking if Confirmations says so")
                continue
            }
            guard let part = (zh ? Self.describeInChinese : Self.describe)(tool, args) else { continue }
            let move = part.prefix(1).uppercased() + part.dropFirst()
            if moves.last?.lowercased() != move.lowercased() { moves.append(move) }
        }
        return moves
    }

    static func appName(_ name: String) -> String {
        if name.contains("/") { return (name as NSString).lastPathComponent }
        guard name.split(separator: ".").count > 2, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) else { return name }
        return url.deletingPathExtension().lastPathComponent
    }
    private static func short(_ text: String) -> String {
        let text = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return text.count > 40 ? text.prefix(39) + "…" : text
    }

    private static func describeInChinese(_ tool: String, _ args: [String: Any]) -> String? {
        func s(_ key: String) -> String? { (args[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        switch tool {
        case "open_app", "activate_app": return "打开 \((s("name") ?? s("app")).map(appName) ?? "一个应用")"
        case "open_url", "browser_navigate": return (s("browser").map { "在 \(Browser.pick(requested: $0, frontmost: nil, running: [])?.name ?? appName($0)) 中" } ?? "") + "打开 " + (s("url").map { address in URL(string: address)?.host() ?? address } ?? "保存的网页")
        case "window_action":
            let window = s("app").map(appName) ?? "窗口"
            let how = ["focus": "切换到 \(window)", "next_window": "切换到下一个窗口", "minimize": "最小化 \(window)", "restore": "恢复 \(window)", "close": "关闭 \(window)", "fullscreen": "全屏显示 \(window)", "maximize": "让 \(window) 占满屏幕",
                       "tile_left": "把 \(window) 放在左边", "tile_right": "把 \(window) 放在右边", "tile_top": "把 \(window) 放在上面", "tile_bottom": "把 \(window) 放在下面"]
            return s("action").flatMap { how[$0] } ?? "排列 \(window)"
        case "press_keys": return "按 \(s("keys") ?? "一个键")"
        case "type_text": return "输入“\(short(s("text") ?? ""))”" + (s("text")?.last?.isNewline == true ? "并按回车" : "")
        case PressWhenShown.toolName: return "点“\(short((s("name") ?? "").split(separator: "|").first.map(String.init) ?? ""))”"
        case "menu_select": return "选择菜单 " + (args["path"] as? [String] ?? []).joined(separator: " › ")
        case confirming: return "发送"
        default: return nil
        }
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
        case PressWhenShown.toolName: return "presses “\((s("name") ?? "").split(separator: "|").first.map { short(String($0)) } ?? "")”"
        case "menu_select": return "chooses " + (args["path"] as? [String] ?? []).joined(separator: " › ")
        case confirming: return "sends it"
        default: return nil   // waiting and the label in the bar
        }
    }
}
