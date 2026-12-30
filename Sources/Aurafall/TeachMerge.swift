import Foundation

/// Two rules that say the same become one by themselves, which can be undone. Two that contradict each other are the user's to decide.
/// Only what is certain counts: found on this Mac by comparing words, without asking an AI.
@MainActor
final class TeachMerge: ObservableObject {
    static let shared = TeachMerge()

    /// One rule that stands for another as well.
    struct Merge: Codable, Equatable, Identifiable {
        let id: UUID, kept: TeachRule, gone: TeachRule
    }
    /// The latest ones, until the user has seen them.
    @Published private(set) var done: [Merge] { didSet { UserDefaults.app.set(try? JSONEncoder().encode(done), forKey: Self.doneKey) } }
    /// Pairs the user wants to keep as they are.
    private var apart: Set<String> { didSet { UserDefaults.app.set(apart.sorted(), forKey: Self.apartKey); objectWillChange.send() } }
    private static let doneKey = "teachMerges", apartKey = "teachKeptApart", kept = 20

    private init() {
        done = UserDefaults.app.data(forKey: Self.doneKey).flatMap { try? JSONDecoder().decode([Merge].self, from: $0) } ?? []
        apart = Set(UserDefaults.app.stringArray(forKey: Self.apartKey) ?? [])
    }

    nonisolated private static func pair(_ a: TeachRule, _ b: TeachRule) -> String { [a.id.uuidString, b.id.uuidString].sorted().joined(separator: " ") }

    // MARK: Merging

    /// Makes one of every two that say the same: the one that counts more often, or else the newer one. Paused rules stay out of it.
    func tidy(_ rules: TeachRules? = nil) {
        let rules = rules ?? .shared
        var left = rules.all.filter { !$0.isPaused }.sorted { $0.changed < $1.changed }, made: [Merge] = [], i = 0
        while i < left.count {
            if let j = left.indices.first(where: { $0 > i && Self.isSame(left[i], left[$0]) && !apart.contains(Self.pair(left[i], left[$0])) }) {
                let older = left[i], newer = left[j], keepsOlder = Self.isBroader(older, than: newer)
                made.append(Merge(id: UUID(), kept: keepsOlder ? older : newer, gone: keepsOlder ? newer : older))
                left.remove(at: keepsOlder ? j : i)
            } else { i += 1 }
        }
        guard !made.isEmpty else { return }
        done = (done + made).suffix(Self.kept)
        rules.drop(Set(made.map(\.gone.id)))
    }
    /// What `id` has become part of, if anything.
    func standIn(for id: UUID) -> UUID {
        var id = id
        for merge in done where merge.gone.id == id { id = merge.kept.id }
        return id
    }

    func undo(_ merge: Merge) {
        guard done.contains(merge) else { return }
        done.removeAll { $0.id == merge.id }
        apart.insert(Self.pair(merge.kept, merge.gone))
        TeachRules.shared.bringBack(merge.gone)
    }
    func seen() { done = [] }

    // MARK: Contradictions

    struct Conflict: Identifiable { let first: TeachRule, second: TeachRule; var id: String { TeachMerge.pair(first, second) } }
    func conflicts(_ section: TeachRule.Section) -> [Conflict] {
        let all = TeachRules.shared.rules(section).filter { !$0.isPaused }
        return all.indices.flatMap { i in all[(i + 1)...].compactMap { other in Self.disagree(all[i], other) && !apart.contains(Self.pair(all[i], other)) ? Conflict(first: all[i], second: other) : nil } }
    }
    func keepBoth(_ conflict: Conflict) { apart.insert(conflict.id) }

    // MARK: Comparing

    nonisolated static func isSame(_ a: TeachRule, _ b: TeachRule) -> Bool { a.section == b.section && isSameCase(a, b) && isSameWish(a.wish, b.wish) }
    /// Whether the user gains nothing from `new`, as `old` says it already.
    nonisolated static func covers(_ old: TeachRule, _ new: TeachRule) -> Bool {
        old.section == new.section && isSameWish(old.wish, new.wish) && (old.isAlways || isSameCase(old, new) && !isBroader(new, than: old))
    }

    /// They count at the same times. "A task on GitHub fails" is part of "a task fails".
    nonisolated static func isSameCase(_ a: TeachRule, _ b: TeachRule) -> Bool {
        let a = RuleKey(a.tidied), b = RuleKey(b.tidied)
        if a.isAlways || b.isAlways { return a.isAlways && b.isAlways }
        guard RuleKey.sites(a.rule.when) == RuleKey.sites(b.rule.when), a.browser == b.browser, isNegative(a.rule.when) == isNegative(b.rule.when) else { return false }
        if a.outcome != nil || b.outcome != nil {
            let one = more(a), other = more(b)
            return a.outcome == b.outcome && (one.isSubset(of: other) || other.isSubset(of: one))
        }
        return a.topics.isEmpty && b.topics.isEmpty ? plain(a.rule.when) == plain(b.rule.when) : a.topics == b.topics
    }
    nonisolated static func isBroader(_ a: TeachRule, than b: TeachRule) -> Bool {
        let a = more(RuleKey(a.tidied)), b = more(RuleKey(b.tidied))
        return a.isStrictSubset(of: b)
    }
    /// What else the condition says besides how something turned out.
    nonisolated private static func more(_ key: RuleKey) -> Set<String> { key.outcome == nil ? key.topics : RuleKey.topics(key.rule.when).subtracting(turnsOut) }
    nonisolated private static let turnsOut: Set<String> = ["quick", "simple", "small", "obvious", "trivial", "easy", "action", "like", "such", "done", "finish", "finished", "complete", "completed", "succeed", "work", "worked", "job", "fail", "failed", "failure", "error", "wrong", "problem", "question", "progress", "after"]

    nonisolated static func isSameWish(_ a: String, _ b: String) -> Bool {
        if let one = TeachRules.brief(in: a), let other = TeachRules.brief(in: b) { return one == other }
        let one = plain(a), other = plain(b)
        return !one.isEmpty && one == other
    }
    /// The words in their order without those that change nothing. Anything else may matter: "use Chrome instead of Safari" isn't "use Safari instead of Chrome".
    nonisolated private static func plain(_ text: String) -> [String] { RuleKey.words(text.replacingOccurrences(of: "’", with: "'")).filter { !small.contains($0) } }
    nonisolated private static let small: Set<String> = ["just", "please", "simply", "a", "an", "the", "me", "my", "your", "it", "always", "then", "请", "就", "的"]
    nonisolated private static func isNegative(_ text: String) -> Bool { RuleKey.has(#"\b(?:not|never|no|without|except|unless)\b|n['’]t\b|不|没|别|除非"#, text) }

    nonisolated static func disagree(_ a: TeachRule, _ b: TeachRule) -> Bool {
        guard a.section == b.section, isSameCase(a, b), !isSameWish(a.wish, b.wish) else { return false }
        if let one = TeachRules.brief(in: a.wish), let other = TeachRules.brief(in: b.wish) { return one != other }
        if a.section == .act, let one = TabReuse.wish(in: a.wish), let other = TabReuse.wish(in: b.wish) { return one != other && RuleKey.sites(a.wish) == RuleKey.sites(b.wish) }
        guard a.section == .say, let one = isShort(a.wish), let other = isShort(b.wish) else { return false }
        return one != other
    }
    /// Whether it wants less or more to be said; nil if that isn't clear.
    nonisolated private static func isShort(_ wish: String) -> Bool? {
        if TeachRules.brief(in: wish) != nil { return true }
        let isLess = RuleKey.has(#"\b(?:short(?:er)?|brief(?:ly)?|concise|one (?:\w+ )?(?:sentence|word)|less|(?:no|without|skip(?: the)?) details?)\b|简短|一句|少说|不要细节"#, wish)
        let isMore = !isLess && RuleKey.has(#"\b(?:in (?:full )?detail|(?:more|all|full|with) (?:the )?details?|detailed|longer|at length|step by step)\b|详细|具体|多说"#, wish)
        return isLess ? true : isMore ? false : nil
    }
}
