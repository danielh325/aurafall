import Foundation

/// Near the Mac, a sentence is heard by it and by a phone in a conversation, and comes twice. Whichever copy comes first is done, and the other is recognised here.
/// Only ever compares what different devices heard: whoever says "next slide" twice wants it twice.
@MainActor final class SaidOnce {
    static let shared = SaidOnce()

    enum Ear: Hashable { case mac, phone(UUID) }
    enum Finding: Equatable {
        case new
        /// Already done. `isLatest`: nothing else has been asked for since.
        case copy(of: Ear, isLatest: Bool)
        /// The other device heard only this part of it, which is done.
        case more(than: String)
    }

    private struct Done {
        let text: String, by: Ear, during: ClosedRange<Date>
        /// What others heard of it, so that a repeat isn't taken for one more copy.
        var copies: [Ear: String] = [:]
    }
    private var done: [Done] = []

    /// A phone may go on trying to send for two minutes.
    private static let kept: TimeInterval = 150
    /// A phone says how long ago it was when it begins to send, so on a slow connection it seems later than it was.
    private static let late: TimeInterval = 2, early: TimeInterval = 0.5

    /// To be asked just before doing it, and `did` told right after if it is done.
    func hears(_ text: String, by ear: Ear, during: ClosedRange<Date>) -> Finding {
        let others = done.indices.filter { done[$0].by != ear && Self.isAtOnce(done[$0], during, ear) }
        let fresh = others.filter { done[$0].copies[ear] == nil }
        func copy(of matches: [Int]) -> Finding {
            matches.forEach { done[$0].copies[ear] = [done[$0].copies[ear], text].compactMap { $0 }.joined(separator: " ") }
            return .copy(of: done[matches.last!].by, isLatest: matches.last! == done.count - 1)
        }
        // The closest in words, then in time.
        let best = fresh.filter { Self.isPart(text, of: done[$0].text) }.max {
            let a = Self.likeness(text, done[$0].text), b = Self.likeness(text, done[$1].text)
            return a != b ? a < b : Self.distance(done[$0].during, during) > Self.distance(done[$1].during, during)
        }
        if let best { return copy(of: [best]) }
        // One device may send in two parts what the other took for one sentence.
        if let whole = others.last(where: { i in done[i].copies[ear].map { Self.isPart($0 + " " + text, of: done[i].text) } ?? false }) { return copy(of: [whole]) }
        let parts = fresh.filter { Self.isPart(done[$0].text, of: text) }
        guard !parts.isEmpty else { return .new }
        let said = parts.map { done[$0].text }.joined(separator: " ")
        if Self.isPart(text, of: said) { return copy(of: parts) }
        parts.forEach { done[$0].copies[ear] = text }
        return .more(than: said)
    }

    func did(_ text: String, by ear: Ear, during: ClosedRange<Date>) {
        done.removeAll { Date().timeIntervalSince($0.during.upperBound) > Self.kept }
        done.append(Done(text: text, by: ear, during: during))
    }

    func forget() { done = [] }

    /// What Claude should know when it gets a sentence whose beginning it already has.
    static func note(_ done: String) -> String { "[Another device heard only this part of it, which you have already been given: \"\(done)\" Don't do that part again, only the rest.]" }

    private static func isAtOnce(_ one: Done, _ during: ClosedRange<Date>, _ ear: Ear) -> Bool {
        // How much later than it really was either of them may seem.
        let oneLate = one.by == .mac ? early : late, thisLate = ear == .mac ? early : late
        return during.lowerBound.addingTimeInterval(-thisLate) <= one.during.upperBound && one.during.lowerBound.addingTimeInterval(-oneLate) <= during.upperBound
    }
    private static func distance(_ a: ClosedRange<Date>, _ b: ClosedRange<Date>) -> TimeInterval { abs(a.upperBound.timeIntervalSince(b.upperBound)) }

    /// Two devices rarely hear exactly the same words, and "15" may be "50". Said at the same moment, mostly the same is enough.
    static func isPart(_ part: String, of whole: String) -> Bool {
        let part = Voice.wordsOrCharacters(part), whole = Voice.wordsOrCharacters(whole)
        guard !part.isEmpty, !whole.isEmpty else { return false }
        if part.count <= whole.count + max(1, whole.count / 4), Double(inCommon(part, whole)) >= 0.6 * Double(part.count) { return true }
        return likeness(part.joined(), whole.joined()) >= 0.65   // "open notes" and "opennodes"
    }

    private static func likeness(_ a: String, _ b: String) -> Double {
        let a = Array(Voice.words(a).joined()), b = Array(Voice.words(b).joined())
        return a.isEmpty || b.isEmpty ? 0 : 2 * Double(inCommon(a, b)) / Double(a.count + b.count)
    }

    /// How many of them come in both, in the same order.
    private static func inCommon<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
        let a = a.prefix(400), b = Array(b.prefix(400))
        var row = [Int](repeating: 0, count: b.count + 1)
        for x in a {
            var corner = 0
            for (i, y) in b.enumerated() { (corner, row[i + 1]) = (row[i + 1], x == y ? corner + 1 : max(row[i + 1], row[i])) }
        }
        return row[b.count]
    }
}
