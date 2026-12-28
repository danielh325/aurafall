import Foundation

/// A Chinese reply with English names in it. Kokoro's Mandarin model was trained with each language put into sounds by its own rules;
/// given English letters as they are, it takes them for sounds, and "GitHub" comes out as "yi tu".
enum MixedText {
    struct Run: Equatable { let text: String, isEnglish: Bool }

    /// "Claude 还在跑 GitHub 的测试" as four runs. Numbers belong to the Chinese around them, unless they are part of a word like "GPT5".
    static func runs(of text: String) -> [Run] {
        var runs: [Run] = [], rest = text[...]
        func add(_ part: Substring, _ isEnglish: Bool) {
            let part = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty { runs.append(Run(text: part, isEnglish: isEnglish)) }
        }
        while let match = rest.firstMatch(of: #/[A-Za-z][A-Za-z0-9'’+&]*(?:[\s\-._\/@]+[A-Za-z][A-Za-z0-9'’+&]*)*/#) {
            add(rest[..<match.range.lowerBound], false)
            add(match.output, true)
            rest = rest[match.range.upperBound...]
        }
        add(rest, false)
        return runs
    }

    /// Sentence by sentence, so that the first is heard while the others are being made. A very long one is taken apart at its commas.
    static func pieces(of text: String, longest: Int = 60) -> [String] {
        var pieces: [String] = [], now = ""
        let all = Array(text)
        for (i, c) in all.enumerated() {
            now.append(c)
            let next = i + 1 < all.count ? all[i + 1] : " "
            let isEnd = "。！？\n".contains(c) || ".!?".contains(c) && next.isWhitespace, isPause = "，；：,;:".contains(c) && !next.isNumber && now.count >= longest
            if isEnd && !"。！？!?”’」』）)".contains(next) || isPause || "”’」』）)".contains(c) && now.dropLast().last.map("。！？".contains) == true { pieces.append(now); now = "" }
        }
        return (pieces + [now]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    /// The sounds of all of it, from each language's own rules.
    static func sounds(of text: String, mandarin: (String) async throws -> String, english: (String) async throws -> String) async throws -> String {
        var sounds = ""
        for run in runs(of: text) {
            // Without a character or number in it, the Mandarin rules leave a text as it is, and the model knows only the plain marks.
            let isMarks = !run.isEnglish && !run.text.contains { $0.isLetter || $0.isNumber }
            let next = run.isEnglish ? try await english(run.text) : isMarks ? String(run.text.compactMap { marks[$0] ?? ($0.isASCII ? $0 : nil) }) : try await mandarin(run.text)
            let isJoined = sounds.isEmpty || next.first.map { ",.!?;:)”".contains($0) } ?? true
            sounds += (isJoined ? "" : " ") + next
        }
        return sounds
    }
    private static let marks: [Character: Character] = ["，": ",", "、": ",", "。": ".", "！": "!", "？": "?", "；": ";", "：": ":", "（": "(", "）": ")", "”": "”", "“": "“", "…": "…"]
}
