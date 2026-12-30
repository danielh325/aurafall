import Foundation

/// A request cut into words, or characters where a language has no spaces. What is compared is `plain`; what goes into a blank is cut from the text itself.
struct SpokenWords {
    let text: String, plain: [String], ranges: [Range<String.Index>]

    /// "please", "now" or "thanks" came after it. In a message that may belong to it.
    let hasMore: Bool

    /// The words of a request, without the "hey, can you" and "please" around it.
    init(_ request: String) {
        let core = QuickRoute.core(request)
        self.init(raw: core, hasMore: !request.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: .punctuationCharacters).lowercased().hasSuffix(core.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: .punctuationCharacters).lowercased()))
    }

    init(raw text: String, hasMore: Bool = false) {
        var plain: [String] = [], ranges: [Range<String.Index>] = [], i = text.startIndex
        while i < text.endIndex {
            if let blank = Blanks.number(at: i, in: text) {
                plain.append("{\(blank.number)}"); ranges.append(i..<blank.end)
                i = blank.end
                continue
            }
            let c = text[i]
            guard c.isLetter || c.isNumber else { i = text.index(after: i); continue }
            var end = text.index(after: i)
            if !Self.isIdeograph(c) { while end < text.endIndex, text[end].isLetter || text[end].isNumber, !Self.isIdeograph(text[end]) { end = text.index(after: end) } }
            let word = text[i..<end].lowercased()
            if !Self.fillers.contains(word) { plain.append(word); ranges.append(i..<end) }
            i = end
        }
        (self.text, self.plain, self.ranges, self.hasMore) = (text, plain, ranges, hasMore)
    }

    subscript(_ part: Range<Int>) -> String { part.isEmpty ? "" : String(text[ranges[part.lowerBound].lowerBound..<ranges[part.upperBound - 1].upperBound]) }

    /// The one place where these words are; nil if there is none, or more than one.
    func only(_ words: [String]) -> Range<Int>? {
        guard !words.isEmpty, words.count <= plain.count else { return nil }
        let places = (0...plain.count - words.count).filter { Array(plain[$0..<$0 + words.count]) == words }
        return places.count == 1 ? places[0]..<places[0] + words.count : nil
    }

    static func isIdeograph(_ c: Character) -> Bool { c.unicodeScalars.first?.properties.isIdeographic == true }
    private static let fillers: Set<String> = ["uh", "uhh", "um", "umm", "uhm", "er", "erm", "hmm", "hm", "mm", "mhm", "嗯", "呃", "额", "唔"]
}

/// Routines in which a part is different each time: "text {1} on Instagram {2}". The numbers stand in the phrase, the steps and the reply.
enum Blanks {
    static func number(at i: String.Index, in text: String) -> (number: Int, end: String.Index)? {
        guard text[i] == "{", let close = text[i...].prefix(4).firstIndex(of: "}"), let n = Int(text[text.index(after: i)..<close]), n > 0 else { return nil }
        return (n, text.index(after: close))
    }
    static func count(in text: String) -> Int { Set(text.matches(of: #/\{(\d{1,2})\}/#).map { String($0.1) }).count }

    // MARK: Filling them

    /// What was said in each blank, if the words fit in exactly one way and nothing in them could mean more than that.
    static func values(_ template: [String], in said: SpokenWords) -> [Int: String]? {
        var found: [[Int: Range<Int>]] = []
        func go(_ t: Int, _ s: Int, _ sofar: [Int: Range<Int>]) {
            guard found.count < 2 else { return }
            guard t < template.count else { if s == said.plain.count { found.append(sofar) }; return }
            guard let n = blank(template[t]) else {
                if s < said.plain.count, said.plain[s] == template[t] { go(t + 1, s + 1, sofar) }
                return
            }
            let least = template.count - t - 1   // each of the rest takes a word at least
            guard said.plain.count - s - least >= 1 else { return }
            for end in s + 1...said.plain.count - least { go(t + 1, end, sofar.merging([n: s..<end]) { $1 }) }
        }
        go(0, 0, [:])
        guard found.count == 1, let one = found.first else { return nil }
        let last = one.max { $0.value.lowerBound < $1.value.lowerBound }?.key
        let values = one.mapValues { said[$0] }
        return values.allSatisfy { isPlain($1, isLast: $0 == last) } ? values : nil
    }
    static func blank(_ word: String) -> Int? { word.first == "{" ? Int(word.dropFirst().dropLast()) : nil }

    /// "…for Messi and open the first one" asks for something else too, "text him" needs to be understood, and "no wait" takes it back.
    static func isPlain(_ value: String, isLast: Bool) -> Bool {
        func has(_ pattern: String) -> Bool { value.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if value.count > 400 || has(pronouns) || has(corrections) || has(further) { return false }
        return isLast || !has(#"\b(?:and|or|but|then|that|saying)\b|[,;:，；：、]|和|或|跟|然后"#)
    }
    private static let pronouns = #"^\W*(?:him|her|them|it|me|us|everyone|everybody|someone|somebody|he|she|they|something|anything|他|她|它|他们|她们|我|大家|某人)\W*$"#
    private static let corrections = #"\b(?:actually|instead|i mean|no,? wait|never ?mind|scratch that|sorry,? (?:no|not))\b|不对|不是,|算了|我是说|改成"#
    private static let further = #"\b(?:and|then|after that|afterwards|also)\W+(?:then\W+|also\W+|please\W+)?(?:open|go|send|text|message|tell|ask|write|type|click|press|play|pause|search|look|find|show|read|scroll|close|quit|turn|set|copy|paste|save|delete|remove|call|email|reply|start|stop|make|create|add|check|put|move|switch|book|buy|download)\b"#
        + #"|(?:然后|接着|再|并且?|顺便|还要)(?:帮我)?(?:打开|去|发|告诉|问|写|输入|点|按|播放|搜|找|看|读|滚|关|退出|设|复制|保存|删|打电话|回复|开始|停|新建|加)"#

    static func fill(_ text: String, _ values: [Int: String], inAddress: Bool = false) -> String {
        values.reduce(text) { $0.replacingOccurrences(of: "{\($1.key)}", with: inAddress ? $1.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $1.value : $1.value) }
    }
    static func fill(_ steps: [[String: Any]], _ values: [Int: String]) -> [[String: Any]] {
        changing(steps) { fill($2, values, inAddress: $1 == "url") }
    }
    /// Every text in the steps, also in those that wait for a yes.
    static func changing(_ steps: [[String: Any]], _ change: (_ tool: String, _ key: String, _ text: String) -> String) -> [[String: Any]] {
        steps.map { step in
            var step = step
            let tool = step["tool"] as? String ?? ""
            step["args"] = (step["args"] as? [String: Any] ?? [:]).map { key, value -> (String, Any) in
                if let text = value as? String { return (key, change(tool, key, text)) }
                if let inner = value as? [[String: Any]] { return (key, changing(inner, change)) }
                return (key, value)
            }.reduce(into: [String: Any]()) { $0[$1.0] = $1.1 }
            return step
        }
    }

    // MARK: Finding them

    /// Something that was done, in the words it was asked for. With blanks, once it is known what changes.
    struct Example {
        let phrase: String, steps: [[String: Any]], say: String, said: SpokenWords
        init(phrase: String, steps: [[String: Any]], say: String) { (self.phrase, self.steps, self.say, said) = (phrase, steps, say, SpokenWords(phrase)) }
    }

    /// The same steps with something else in them, both times what the user had said: what they have in common, and what the second was asked with. Nil if anything differs that wasn't said.
    static func common(_ a: Example, _ b: Example) -> (example: Example, other: String)? {
        let saidA = a.said, saidB = b.said
        guard count(in: a.phrase) == 0, count(in: b.phrase) == 0, a.steps.count == b.steps.count else { return nil }
        var blanks: [(a: [String], b: [String])] = []
        func number(_ inA: [String], _ inB: [String]) -> Int? {
            if let known = blanks.firstIndex(where: { $0.a == inA && $0.b == inB }) { return known + 1 }
            guard blanks.count < 4, saidA.only(inA) != nil, saidB.only(inB) != nil else { return nil }
            blanks.append((inA, inB))
            return blanks.count
        }
        func join(_ a: String, _ b: String, isAddress: Bool) -> String? {
            if a == b { return a }
            let piecesA = Pieces(a, isAddress), piecesB = Pieces(b, isAddress), wordsA = piecesA.words, wordsB = piecesB.words, short = min(wordsA.count, wordsB.count)
            guard short > 0 else { return nil }
            var before = 0, after = 0
            while before < short, wordsA[before] == wordsB[before] { before += 1 }
            while after < short - before, wordsA[wordsA.count - 1 - after] == wordsB[wordsB.count - 1 - after] { after += 1 }
            // "I'm late" and "I'm tired" begin the same only by chance, as all of it is what was said. So as little as possible is taken for fixed.
            for fixed in 0...before + after {
                for start in 0...min(before, fixed) where fixed - start <= after {
                    let endA = wordsA.count - (fixed - start), endB = wordsB.count - (fixed - start)
                    guard start < endA, start < endB, saidA.only(Array(wordsA[start..<endA])) != nil, saidB.only(Array(wordsB[start..<endB])) != nil else { continue }
                    let headA = piecesA.head(start), headB = piecesB.head(start), tailA = piecesA.tail(endA), tailB = piecesB.tail(endB)
                    guard headA == headB, tailA == tailB || !isAddress && isOnlyPunctuation(tailA) && isOnlyPunctuation(tailB) else { continue }
                    guard let n = number(Array(wordsA[start..<endA]), Array(wordsB[start..<endB])) else { continue }
                    return headA + "{\(n)}" + (tailA == tailB ? tailA : "")
                }
            }
            return nil
        }
        func join(_ a: [[String: Any]], _ b: [[String: Any]]) -> [[String: Any]]? {
            guard a.count == b.count else { return nil }
            var joined: [[String: Any]] = []
            for (one, two) in zip(a, b) {
                let tool = one["tool"] as? String ?? "", argsA = one["args"] as? [String: Any] ?? [:], argsB = two["args"] as? [String: Any] ?? [:]
                guard tool == two["tool"] as? String, Set(argsA.keys) == Set(argsB.keys) else { return nil }
                var args = argsA
                for key in argsA.keys.sorted() {
                    if let x = argsA[key] as? String, let y = argsB[key] as? String {
                        if ["label", "say", "description"].contains(key) { continue }   // only how it is told, see below
                        guard let text = join(x, y, isAddress: key == "url"), text == x || mayChange(tool, key, text) else { return nil }
                        args[key] = text
                    } else if let x = argsA[key] as? [[String: Any]], let y = argsB[key] as? [[String: Any]] {
                        guard let inner = join(x, y) else { return nil }
                        args[key] = inner
                    } else if !NSDictionary(dictionary: ["v": argsA[key]!]).isEqual(to: ["v": argsB[key]!]) { return nil }
                }
                joined.append(["tool": tool, "args": args])
            }
            return joined
        }
        guard let steps = join(a.steps, b.steps), !blanks.isEmpty, let phrase = template(saidA, blanks.map(\.a)), let other = template(saidB, blanks.map(\.b)) else { return nil }
        // What waits for a yes is told in the words it was asked for. A reply stays only if it says the same both times.
        let told = changing(steps) { $1 == "description" ? phrase : $2 }
        let sayA = put(blanks.map(\.a), in: a.say), sayB = put(blanks.map(\.b), in: b.say)
        return (Example(phrase: phrase, steps: told, say: sayA == sayB ? sayA : "Done."), other)
    }

    private static func put(_ values: [[String]], in text: String) -> String {
        var text = text
        for (i, value) in values.enumerated() {
            let said = SpokenWords(raw: text)
            guard let place = said.only(value) else { continue }
            text.replaceSubrange(said.ranges[place.lowerBound].lowerBound..<said.ranges[place.upperBound - 1].upperBound, with: "{\(i + 1)}")
        }
        return text
    }

    /// "Go to {1}" would answer to nearly everything, so which app or website it is stays fixed, and which keys.
    private static func mayChange(_ tool: String, _ key: String, _ text: String) -> Bool {
        switch (tool, key) {
        case ("type_text", "text"), (PressWhenShown.toolName, "name"), ("wait", "until"): true
        case (_, "url"): text.prefix { $0 != "{" }.count { $0 == "/" } >= 3
        default: false
        }
    }

    /// The phrase with its blanks, unless nobody could tell where one ends, or too little is left to know it by.
    private static func template(_ said: SpokenWords, _ blanks: [[String]]) -> String? {
        let places = blanks.compactMap(said.only)
        guard places.count == blanks.count else { return nil }
        let sorted = places.enumerated().sorted { $0.element.lowerBound < $1.element.lowerBound }
        for (one, next) in zip(sorted, sorted.dropFirst()) where one.element.upperBound >= next.element.lowerBound { return nil }
        guard said.plain.count - places.reduce(0, { $0 + $1.count }) >= 2 else { return nil }
        var text = said.text
        for (i, place) in sorted.reversed() { text.replaceSubrange(said.ranges[place.lowerBound].lowerBound..<said.ranges[place.upperBound - 1].upperBound, with: "{\(i + 1)}") }
        return text
    }

    /// Whether this was one more of the same: the steps with their blanks filled. Returns how it was asked for, with the blanks.
    static func other(_ template: Example, _ new: Example) -> String? {
        var values: [Int: [String]] = [:]
        func fits(_ a: String, _ b: String, isAddress: Bool) -> Bool {
            guard count(in: a) > 0 else { return a == b }
            let pattern = Pieces(a, isAddress), text = Pieces(b, isAddress)
            guard let i = pattern.words.firstIndex(where: { blank($0) != nil }), let n = blank(pattern.words[i]), pattern.words.count { blank($0) != nil } == 1 else { return false }
            let after = pattern.words.count - i - 1, end = text.words.count - after
            guard end > i, pattern.head(i) == text.head(i), pattern.words.suffix(after) == text.words.suffix(after) else { return false }
            let value = Array(text.words[i..<end])
            if let known = values[n] { return known == value }
            values[n] = value
            return true
        }
        func fits(_ a: [[String: Any]], _ b: [[String: Any]]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { one, two in
                let argsA = one["args"] as? [String: Any] ?? [:], argsB = two["args"] as? [String: Any] ?? [:]
                return one["tool"] as? String == two["tool"] as? String && Set(argsA.keys) == Set(argsB.keys) && argsA.keys.sorted().allSatisfy { key in
                    if ["label", "say", "description"].contains(key) { return true }
                    if let x = argsA[key] as? String, let y = argsB[key] as? String { return fits(x, y, isAddress: key == "url") }
                    if let x = argsA[key] as? [[String: Any]], let y = argsB[key] as? [[String: Any]] { return fits(x, y) }
                    return NSDictionary(dictionary: ["v": argsA[key]!]).isEqual(to: ["v": argsB[key]!])
                }
            }
        }
        let n = count(in: template.phrase)
        guard n > 0, count(in: new.phrase) == 0, fits(template.steps, new.steps), values.count == n else { return nil }
        return Self.template(new.said, (1...n).compactMap { values[$0] })
    }

    private static func isOnlyPunctuation(_ text: String) -> Bool { !text.contains { $0.isLetter || $0.isNumber || $0.isNewline } }

    /// A text cut into the words that are compared and what is between them. In an address, "messi+goals" and "messi%20goals" are two words.
    private struct Pieces {
        let text: String, words: [String]
        private let ranges: [Range<String.Index>]

        init(_ text: String, _ isAddress: Bool) {
            var words: [String] = [], ranges: [Range<String.Index>] = [], i = text.startIndex
            while i < text.endIndex {
                if let blank = Blanks.number(at: i, in: text) { words.append("{\(blank.number)}"); ranges.append(i..<blank.end); i = blank.end; continue }
                // One word, with its letters that are written as %E4%BD%A0.
                var end = i
                while end < text.endIndex {
                    if isAddress, text[end] == "%", let last = text.index(end, offsetBy: 3, limitedBy: text.endIndex), let byte = UInt8(text[text.index(after: end)..<last], radix: 16) {
                        guard byte >= 128 || Character(UnicodeScalar(byte)).isLetter || Character(UnicodeScalar(byte)).isNumber else { break }
                        end = last
                    } else if text[end].isLetter || text[end].isNumber {
                        if SpokenWords.isIdeograph(text[end]) { if end == i { end = text.index(after: end) }; break }
                        end = text.index(after: end)
                    } else { break }
                }
                guard end > i else {
                    i = isAddress && text[i] == "%" ? text.index(i, offsetBy: 3, limitedBy: text.endIndex) ?? text.endIndex : text.index(after: i)
                    continue
                }
                let word = isAddress ? text[i..<end].removingPercentEncoding ?? String(text[i..<end]) : String(text[i..<end])
                // Several characters of Chinese in an address are one piece of it, but several words of what was said.
                words.append(word.lowercased()); ranges.append(i..<end)
                i = end
            }
            if words.contains(where: { $0.count > 1 && $0.contains(where: SpokenWords.isIdeograph) }) {
                var split: [String] = [], places: [Range<String.Index>] = []
                for (word, range) in zip(words, ranges) {
                    let parts = SpokenWords(raw: word).plain
                    guard parts.count > 1 else { split.append(word); places.append(range); continue }
                    for (n, part) in parts.enumerated() { split.append(part); places.append(n == 0 ? range : range.upperBound..<range.upperBound) }
                }
                (words, ranges) = (split, places)
            }
            (self.text, self.words, self.ranges) = (text, words, ranges)
        }
        func head(_ n: Int) -> String { n < ranges.count ? String(text[..<ranges[n].lowerBound]) : text }
        func tail(_ n: Int) -> String { n == 0 ? text : String(text[ranges[n - 1].upperBound...]) }
    }

    // MARK: How they are shown

    /// {name}, {search} or {text}, by what is done with it.
    static func names(_ count: Int, in steps: [[String: Any]]) -> [String] {
        guard count > 0 else { return [] }
        var kinds: [Int: String] = [:]
        func look(_ steps: [[String: Any]], isSending: Bool) {
            for (i, step) in steps.enumerated() {
                for (key, value) in step["args"] as? [String: Any] ?? [:] {
                    if let inner = value as? [[String: Any]] { look(inner, isSending: true); continue }
                    guard let text = value as? String, key != "description" else { continue }
                    let sends = isSending || steps.dropFirst(i + 1).first?["tool"] as? String == "confirm_action"
                    for n in 1...count where text.contains("{\(n)}") && (kinds[n] == nil || kinds[n] == "text") { kinds[n] = key == "url" ? "search" : key == "text" && (sends || steps.count == i + 1) ? "text" : "name" }
                }
            }
        }
        look(steps, isSending: false)
        var used: [String: Int] = [:]
        return (1...count).map { n in
            let kind = kinds[n] ?? "text"
            used[kind, default: 0] += 1
            return used[kind]! > 1 ? "\(kind) \(used[kind]!)" : kind
        }
    }
}
