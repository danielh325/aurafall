import Foundation

/// What is to be read aloud, piece by piece. It may still be growing while the beginning is already heard.
@MainActor
final class Script {
    private(set) var parts: [String] = [], isWhole = false
    var text: String { parts.joined(separator: " ") }
    /// Called whenever there is more.
    var onMore: (() -> Void)?
    /// Called once, when the first of it can be heard.
    var onSound: (() -> Void)?
    func soundBegins() { onSound?(); onSound = nil }
    var isBrief = false   // nothing follows it, not even the usual pause
    private let limit: Int   // characters
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int = .max) { self.limit = limit }
    convenience init(_ text: String, limit: Int = .max) {
        self.init(limit: limit)
        add(text)
        end()
    }

    /// Past the limit, it ends with a whole sentence.
    func add(_ text: String) {
        guard !isWhole, text.contains(where: { $0.isLetter || $0.isNumber }) else { return }   // Kokoro fails on an emoji by itself, and another voice would begin all over again
        let left = limit - parts.reduce(0) { $0 + $1.count }
        let fits = PhoneLink.shortened(text, to: left)
        if text.count <= left || parts.isEmpty || fits.last.map(".!?。！？".contains) == true { parts.append(fits) }
        if text.count > left { isWhole = true }
        wake()
        onMore?()
    }

    func end() {
        isWhole = true
        wake()
    }

    /// Waits for it if it isn't there yet; nil once there are no more.
    func part(_ i: Int) async -> String? {
        while i >= parts.count, !isWhole { await withCheckedContinuation { waiting.append($0) } }
        return i < parts.count ? parts[i] : nil
    }

    private func wake() {
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

/// Takes whole sentences off a text that is still being written.
struct SentenceReader {
    private var read = 0   // characters

    /// The sentences finished since the last time, or nil. Whether one is over only shows once something follows it: "3." may become "3.5".
    mutating func next(in text: String) -> String? {
        let new = Array(text.dropFirst(read))
        guard let end = Self.lastEnd(in: new) else { return nil }
        read += end
        return Self.trimmed(new[..<end])
    }

    /// Everything that hasn't been taken yet.
    func rest(of text: String) -> String { Self.trimmed(Array(text.dropFirst(read))[...]) }

    private static func trimmed(_ text: ArraySlice<Character>) -> String { String(text).trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func lastEnd(in text: [Character]) -> Int? {
        var last: Int?, i = 0
        while i < text.count {
            defer { i += 1 }
            let isChinese = "。！？".contains(text[i])
            guard isChinese || ".!?…\n".contains(text[i]) else { continue }
            var next = i + 1
            while next < text.count, ".!?。！？…\"”’」』）)*_".contains(text[next]) { next += 1 }   // what belongs to its end
            var isOver = isChinese || text[i] == "\n" || next < text.count && text[next].isWhitespace && !(text[i] == "." && next == i + 1 && isAbbreviation(text[..<i]))
            while next < text.count, text[next].isWhitespace { isOver = isOver || text[next].isNewline; next += 1 }
            guard next < text.count else { return last }   // nothing follows yet
            if isOver { last = next }
            i = next - 1
        }
        return last
    }

    private static let abbreviations: Set<String> = ["e.g", "i.e", "etc", "vs", "mr", "mrs", "ms", "dr", "prof", "st", "no", "approx", "ca", "cf", "fig", "vol", "inc", "ltd", "jr", "sr", "a.m", "p.m", "u.s", "u.k"]
    /// Whether the dot after this belongs to the word: "e.g.", "Dr.", "J." or the "1." of a list.
    private static func isAbbreviation(_ before: ArraySlice<Character>) -> Bool {
        let word = before.reversed().prefix { !$0.isWhitespace && !"(\"“".contains($0) }.reversed(), text = String(word).lowercased()
        if abbreviations.contains(text) || text.count == 1 && text != "i" && text.first!.isLetter { return true }
        let isAtStart = before.dropLast(word.count).reversed().prefix { $0 != "\n" }.allSatisfy(\.isWhitespace)
        return isAtStart && text.count < 3 && text.allSatisfy(\.isNumber)
    }

    /// "Let me have a look." is about what Claude does next, so it is no reply yet.
    static func isAnnouncement(_ text: String) -> Bool {
        text.range(of: #"(?i)(^|[.!?]\s+)((ok|okay|sure|alright|right|got it)[,.!]?\s+)?(let me|let['’]s|i['’]ll|i will|i['’]m going to|i am going to|i['’]m (checking|looking|opening)|(checking|looking|opening)\b|one moment|hold on|now i)\b"#, options: .regularExpression) != nil
            || text.range(of: #"(^|[。！？，])\s*(让我|我来|我先|我这就|我去|我会先|我现在|稍等|等一下|正在)"#, options: .regularExpression) != nil
    }
}
