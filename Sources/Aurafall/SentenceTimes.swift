import Foundation

/// Works out which sentences of a text each part of its sound holds. A voice hands over whole sentences, the first by itself and later short ones together, but doesn't say which:
/// how long the sound is tells it.
struct SentenceTimes {
    private let sentences: [String], weights: [Double]
    private var next = 0, said = 0.0, seconds = 0.0
    private let usual: Double   // weight per second

    init(_ text: String, speed: Double = 1) {
        sentences = Self.sentences(of: text)
        weights = sentences.map(Self.weight)
        usual = 16.5 * max(0.3, speed)
    }

    /// The sentences that the next so many seconds hold, and when each begins in them.
    mutating func next(_ length: Double) -> [(at: Double, text: String)] {
        guard next < sentences.count, length > 0 else { return [] }
        let rate = seconds > 1 ? said / seconds : usual, expected = rate * length
        var end = next + 1, sum = weights[next]
        while end < sentences.count, abs(sum + weights[end] - expected) < abs(sum - expected) { sum += weights[end]; end += 1 }
        var before = 0.0, found: [(at: Double, text: String)] = []
        for i in next..<end {
            found.append((length * before / sum, sentences[i]))
            before += weights[i]
        }
        (next, said, seconds) = (end, said + sum, seconds + length)
        return found
    }

    /// About how many letters of English take as long to say. Even the shortest sentence takes a while, with the pause after it.
    private static func weight(_ text: String) -> Double {
        text.unicodeScalars.reduce(7) { $0 + ((0x3400...0x9FFF).contains($1.value) ? 3.4 : CharacterSet.decimalDigits.contains($1) ? 3 : 1) }
    }

    static func sentences(of text: String) -> [String] {
        var reader = SentenceReader(), found: [String] = [], isAfterEnd = false
        for i in text.indices {   // only where one may just have ended
            let c = text[i]
            if isAfterEnd, !c.isWhitespace, let one = reader.next(in: String(text[...i])), !one.isEmpty { found.append(one) }
            isAfterEnd = ".!?…\n。！？\"”’」』）)*_".contains(c) || isAfterEnd && c.isWhitespace
        }
        let rest = reader.rest(of: text)
        return (found + [rest]).filter { $0.contains { $0.isLetter || $0.isNumber } }
    }
}
