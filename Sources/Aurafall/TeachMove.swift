import Foundation

/// Makes rules of what was taught before there were any: lessons from reactions, comments on replies and lines of the custom instructions. Only when the user asks for it, one at a
/// time, and until then each of them counts the way it always has.
@MainActor
enum TeachMove {
    enum Source: Equatable { case lesson(ReactionLog.Lesson), correction(Teaching.Correction), line(String) }

    /// A rule to begin with, which the user can change before saving it.
    static func rule(for source: Source, _ log: ReactionLog? = nil) -> TeachRule {
        switch source {
        case .lesson(let lesson):
            let isAboutReply = (log ?? .shared).isAboutReply(lesson)
            return scoped(lesson.text, isAboutReply: isAboutReply) ?? TeachRule(section: isAboutReply ? .say : .act, when: "", wish: lesson.text)
        case .line(let line): return scoped(line, isAboutReply: false) ?? TeachRule(section: .act, when: "", wish: line)
        case .correction(let c):
            let when = ReplyLength.situation(of: c.request) == .question ? "I ask a question" : "a task is done"
            switch ReplyLength.verdict(c.comment) {
            case .tooLong: return TeachRule(section: .say, when: when, wish: "Keep it shorter: only the result, in one short sentence")
            case .tooShort: return TeachRule(section: .say, when: when, wish: "Say a little more, with the details worth knowing")
            case nil: return scoped(c.comment, isAboutReply: true) ?? TeachRule(section: .say, when: when, wish: c.comment)
            }
        }
    }

    /// Saves it, and takes what it came from away, so that nothing counts twice.
    @discardableResult
    static func accept(_ source: Source, as rule: TeachRule, _ log: ReactionLog? = nil) -> TeachRule? {
        guard let saved = TeachRules.shared.save(rule) else { return nil }
        switch source {
        case .lesson(let lesson): (log ?? .shared).became([lesson.id: saved.id])
        case .correction(let correction): Teaching.shared.drop(correction)
        case .line(let line):
            var lines = AppSettings.shared.customInstructions.components(separatedBy: .newlines)
            if let i = lines.firstIndex(where: { Self.bare($0) == line }) { lines.remove(at: i) }
            AppSettings.shared.customInstructions = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            Agent.shared.restartWhenIdle()
        }
        return saved
    }

    /// The custom instructions line by line, those that can be a rule.
    static var lines: [String] {
        AppSettings.shared.customInstructions.components(separatedBy: .newlines).map(bare).filter { !$0.isEmpty && TeachRule(section: .act, when: "", wish: $0).problem == nil }
    }
    private static func bare(_ line: String) -> String { line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"^(?:[-•*–]|\d+[.)])\s+"#, with: "", options: .regularExpression) }

    /// A rule, if the words say themselves when they count: "Email summaries: one sentence", "When I say browser, use Chrome", "“浏览器”指 Chrome".
    nonisolated static func scoped(_ text: String, isAboutReply: Bool) -> TeachRule? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func rule(_ when: some StringProtocol, _ wish: some StringProtocol) -> TeachRule? {
            let wish = wish.trimmingCharacters(in: .whitespaces), when = when.trimmingCharacters(in: .whitespaces)
            let isSaying = isAboutReply || RuleKey.has(#"\b(?:say|tell|repl(?:y|ies)|answer|mention|summar\w+|sentences?|words?|brief(?:ly)?|short(?:er)?|details?)\b|回答|回复|告诉|只说|别说|一句|简短|详细"#, wish)
            let rule = TeachRule(section: isSaying ? .say : .act, when: when, wish: wish.prefix(1).uppercased() + wish.dropFirst()).tidied
            return rule.problem == nil && !rule.isAlways ? rule : nil
        }
        if let m = text.wholeMatch(of: #/[“"「](.{1,40}?)[”"」]\s*(?:means|is|指的?是?|是).+/#) { return TeachRule(section: .act, when: "I say “\(m.1)”", wish: text).tidied }
        if let m = text.wholeMatch(of: #/(?i)(?:when(?:ever)?|if|for)\s+([^,:]{2,90})[,:]\s*(.+)/#) { return rule(m.1, m.2) }
        if let m = text.wholeMatch(of: #/(?i)((?:after|before|in|on)\s+[^,:]{2,90})[,:]\s*(.+)/#) { return rule(m.1, m.2) }
        if let m = text.wholeMatch(of: #/(?:当|如果|要是)(.{1,60}?)(?:的时候|时)?[，,]\s*(.+)/#) { return rule(m.1, m.2) }
        if let m = text.wholeMatch(of: #/([^,.:：，。]{2,50})[:：]\s*(.+)/#) { return rule(m.1, m.2) }
        return nil
    }
}
