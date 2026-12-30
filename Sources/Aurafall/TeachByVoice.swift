import Foundation

/// "From now on, when a task fails, tell me why in one sentence": a rule for Settings › Teach, read back as a whole and saved only after a yes.
@MainActor
enum TeachByVoice {
    static let toolName = "save_rule"

    static let definition: [String: Any] = tool(toolName,
        "Save a lasting rule for how you tell the user things or how you do things, when they want that from now on (\"next time\", \"from now on\", \"when a task fails, tell me why in one sentence\"). "
        + "Not for a correction of this one request, not for facts, which go to remember, and not for what they want to be asked about first, which goes to \(SettingsByName.toolName). If you can't tell whether they mean your wording or your actions, or how far it reaches "
        + "(\"next time use the existing tab\": on Instagram, in one browser, or on all websites?), ask exactly that with ask_user first. "
        + "It is about similar requests in the future, so leave out people's names, what a message says and what is on the screen just now. The user hears the whole rule and has to say yes, so don't ask that yourself.", [
            "section": prop("string", "say (wording, length, what replies mention) or act (how things are carried out)"),
            "when": prop("string", "the condition in a few words, without \"when\", such as 'a task fails' or 'I ask for my Instagram DMs'; 'always' only if they mean everything"),
            "do": prop("string", "what to do then, one short sentence, in their language"),
            "replaces": prop("string", "the id of a rule this changes, as this tool named it"),
            "is_new": prop("boolean", "true if they want it besides the similar rules this tool named"),
        ], required: ["section", "when", "do"])

    static func handle(_ a: [String: Any]) async throws -> ToolResult {
        guard !TaskScheduler.shared.isActing else { throw ToolError.failed("A scheduled task can't teach rules.") }
        guard let section = TeachRule.Section(rawValue: a["section"] as? String ?? "") else { throw ToolError.invalid("Not saved. section has to be say or act. If you can't tell which the user means, ask them.") }
        guard let when = (a["when"] as? String)?.trimmingCharacters(in: .whitespaces), !when.isEmpty else { throw ToolError.invalid("Not saved: when is missing. Ask the user when it should count.") }
        let rule = TeachRule(section: section, when: when, wish: a["do"] as? String ?? "").tidied
        if let problem = rule.problem { throw ToolError.failed("Not saved. \(problem) Tell the user so.") }
        let rules = TeachRules.shared
        if let old = rules.all.first(where: { !$0.isPaused && ($0.isSame(as: rule) || TeachMerge.covers($0, rule)) }) { return ToolResult(text: "That rule is there already: \(old.text)") }
        var old: TeachRule?
        if let id = a["replaces"] as? String, !id.isEmpty {
            guard let found = rules.all.first(where: { $0.id.uuidString.hasPrefix(id.uppercased()) && id.count >= 4 }) else { throw ToolError.invalid("Not saved: there is no rule \(id).") }
            old = found
        } else if a["is_new"] as? Bool != true {
            let similar = rules.overlaps(rule).prefix(5)
            if !similar.isEmpty {
                return ToolResult(text: "Not saved yet. There are similar rules:\n" + similar.map { "\($0.id.uuidString.prefix(8)): \($0.text)\($0.isPaused ? " (paused)" : "")" }.joined(separator: "\n")
                    + "\nIf the new one changes one of these, call this again with replaces. If it only adds to them, call it again with is_new true. If you can't tell, ask the user.")
            }
        }
        guard await offer(rule, replacing: old) else {
            return ToolResult(text: "Not saved: the user didn't say yes. Only if their next message says what they want instead, call this again; otherwise leave it.", isError: true)
        }
        return ToolResult(text: "Saved. It counts from their next request on, and they can change it in Settings › Teach.")
    }

    /// Reads it back and saves it after a yes. Anything else, and nothing is kept.
    static func offer(_ rule: TeachRule, replacing old: TeachRule? = nil) async -> Bool {
        let question = question(rule, replacing: old, inChinese: Language.of(rule.wish).isChinese)
        guard await Session.shared.confirm(question, seconds: PhoneLink.confirmSeconds, takesYes: true, asTask: true, spoken: question) else { return false }
        return TeachRules.shared.save(rule, replacing: old?.id) != nil
    }

    static func question(_ rule: TeachRule, replacing old: TeachRule?, inChinese: Bool) -> String {
        if inChinese {
            let what = (rule.isAlways ? "任何时候" : "当\(rule.when)") + "：\(rule.wish)"
            return (old == nil ? "要保存这条“\(rule.section == .say ? "怎么说" : "怎么做")”的规则吗？" : "要把规则“\(old!.wish)”改成这样吗？") + what
        }
        let kind = rule.section == .say ? "how I say things" : "how I do things"
        return (old.map { "Change this rule for \(kind)? Before: \($0.text.ended) Now:" } ?? "Save this rule for \(kind)?") + " " + rule.text.ended
    }
}

private extension String {
    var ended: String { last.map { ".!?。！？”".contains($0) } == true ? self : self + "." }
}
