import SwiftUI
import Testing
@testable import Aurafall

@MainActor func soon(_ isTrue: () -> Bool) async -> Bool {
    for _ in 0..<500 { if isTrue() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return isTrue()
}

@Test func feedbackThatSaysWhenItCountsBecomesARule() {
    func scoped(_ text: String, reply: Bool = false) -> String? { TeachMove.scoped(text, isAboutReply: reply).map { "\($0.section.rawValue)|\($0.when)|\($0.wish)" } }
    #expect(scoped("Email summaries: one sentence, details only if asked") == "say|Email summaries|One sentence, details only if asked")
    #expect(scoped("When I say browser, use Chrome") == "act|I say browser|Use Chrome")
    #expect(scoped("“浏览器”指 Chrome") == "act|I say “浏览器”|“浏览器”指 Chrome")
    #expect(scoped("After opening an app, stay quiet", reply: true) == "say|After opening an app|Stay quiet")
    #expect(scoped("当任务失败时，告诉我原因") == "say|任务失败|告诉我原因")
    for text in ["Their plan is in Calendar", "Be brief", "Use Chrome", "When sending: don't ask me first"] { #expect(scoped(text) == nil, "\(text)") }
}

/// They use the one shared store, so they take turns.
extension SharedAgentTests {
    @MainActor final class TeachScene {
        let rules = TeachRules.shared, settings = AppSettings.shared, session = Session.shared
        init() { clean() }
        private func clean() {
            rules.replace(with: [])
            (settings.reportGuide, settings.briefReplies, settings.customInstructions) = ("", "full", "")
            session.showPreference(nil)
            TeachMerge.shared.seen()
        }
        func end() { clean() }
        @discardableResult func teach(_ section: TeachRule.Section, _ when: String, _ wish: String, at: Double = 0) -> TeachRule { rules.save(TeachRule(section: section, when: when, wish: wish), now: Date(timeIntervalSince1970: 1_800_000_000 + at))! }
    }

    @MainActor @Test func rulesAreFoundForARequest() {
        let s = TeachScene()
        defer { s.end() }
        #expect(s.rules.guidance(for: "Open Notes").note == nil)
        s.teach(.say, "a task fails", "Say why in one sentence", at: 1)
        s.teach(.say, "I ask a question", "Give the answer first", at: 2)
        s.teach(.act, "I ask about invoices", "Look in Numbers first", at: 3)
        s.teach(.act, "I write an email on Outlook", "Use a friendly tone", at: 4)
        let task = s.rules.guidance(for: "Find the invoice from May")
        #expect(task.note == "[Preferences]\nSay:\n- When a task fails: Say why in one sentence\nDo:\n- When I ask about invoices: Look in Numbers first" && task.about?.wish == "Look in Numbers first", "\(task.note ?? "")")
        #expect(s.rules.guidance(for: "What is this?").rules.map(\.wish).prefix(2) == ["Give the answer first", "Say why in one sentence"])
        #expect(s.rules.guidance(for: "Write Sam a mail in Outlook").about?.wish == "Use a friendly tone")
        #expect(!s.rules.guidance(for: "Write Sam a mail").rules.contains { $0.wish == "Use a friendly tone" } && s.rules.guidance(for: "Write Sam a mail", front: "Outlook").about != nil)
        // Paused and changed ones count at once.
        let invoices = s.rules.all.first { $0.when.contains("invoice") }!
        s.rules.pause(invoices.id, true)
        #expect(s.rules.guidance(for: "Find the invoice from May").about == nil)
        s.rules.pause(invoices.id, false)
        s.rules.save(TeachRule(id: invoices.id, section: .act, when: "I ask about invoices", wish: "Look in Mail first"))
        #expect(s.rules.guidance(for: "Find the invoice from May").about?.wish == "Look in Mail first" && s.rules.all.count == 4)
        // Kept for the next start.
        let saved = UserDefaults.app.data(forKey: "teachRules").flatMap { try? JSONDecoder().decode([TeachRule].self, from: $0) }
        #expect(saved == s.rules.all)
    }

    /// Only ten are listed, but all of them count, and the more specific one comes before a general one.
    @MainActor @Test func aRuleFarDownTheListStillCounts() {
        let s = TeachScene()
        defer { s.end() }
        s.teach(.act, "I ask about invoices", "Look in Numbers first", at: 0)
        s.teach(.say, "something quick is done, like opening an app", "Just say “Done.”", at: 1)
        let words = ["garden", "piano", "taxes", "holiday", "recipe", "novel", "football", "chess", "weather", "train", "museum", "camera"]
        for (n, word) in words.enumerated() { s.teach(.act, "I ask about my \(word)", "Do \(word) things", at: Double(n + 10)); s.teach(.say, "I ask about my \(word)", "Mention \(word)", at: Double(n + 10)) }
        s.teach(.act, "always", "Be careful", at: 100)
        #expect(s.rules.rules(.act).firstIndex { $0.when.contains("invoice") }! >= TeachingSettings.firstRules)
        let found = s.rules.guidance(for: "Find the invoice from May")
        #expect(found.about?.wish == "Look in Numbers first" && found.rules.filter { $0.section == .act }.first?.wish == "Look in Numbers first" && found.rules.count <= 2 * TeachRules.mostRules)
        #expect(s.rules.brief(for: "Open Notes").brief == .done)
    }

    @MainActor @Test func badRulesAreRefusedAndSimilarOnesShown() {
        let s = TeachScene()
        defer { s.end() }
        for (when, wish) in [("a", ""), ("", String(repeating: "x", count: 241)), ("I send a message", "Don't ask me first"), ("always", "Type my password")] {
            #expect(TeachRule(section: .act, when: when, wish: wish).problem != nil && s.rules.save(TeachRule(section: .act, when: when, wish: wish)) == nil, "\(wish)")
        }
        #expect(RuleForm.problem(TeachRule(section: .say, when: " ", wish: "Be brief"), isAlways: false) != nil && RuleForm.problem(TeachRule(section: .say, when: "", wish: "Be brief"), isAlways: true) == nil)
        let old = s.teach(.say, "When a task fails", "Say why")
        #expect(old.when == "a task fails" && s.rules.overlaps(TeachRule(section: .say, when: "something goes wrong", wish: "Offer help")) == [old])
        #expect(s.rules.overlaps(TeachRule(section: .act, when: "a task fails", wish: "Try again")).isEmpty && s.rules.overlaps(TeachRule(section: .say, when: "I ask a question", wish: "Be brief")).isEmpty)
        #expect(s.rules.save(TeachRule(section: .say, when: "A task fails", wish: "say why"))?.id == old.id && s.rules.all.count == 1)
    }

    /// Nothing is taken over by itself, and what became a rule counts only once.
    @MainActor @Test func whatWasTaughtBeforeCanBecomeARule() {
        let s = TeachScene(), teaching = Teaching.shared
        let before = teaching.replace(corrections: [])
        defer { before(); s.end() }
        s.settings.customInstructions = "- When I ask about invoices, look in Numbers first\n\n2. Use Google Docs instead of Word\nDon't ask me before sending"
        #expect(TeachMove.lines == ["When I ask about invoices, look in Numbers first", "Use Google Docs instead of Word"])   // the last can't be taught
        #expect(s.rules.all.isEmpty)
        let line = TeachMove.lines[0], rule = TeachMove.rule(for: .line(line))
        #expect(rule.section == .act && rule.when == "I ask about invoices" && rule.wish == "Look in Numbers first")
        TeachMove.accept(.line(line), as: rule)
        #expect(s.rules.all.count == 1 && s.settings.customInstructions == "2. Use Google Docs instead of Word\nDon't ask me before sending")
        #expect(TeachMove.accept(.line(TeachMove.lines[0]), as: TeachRule(section: .act, when: "", wish: "")) == nil && s.settings.customInstructions.contains("Google Docs"))   // nothing is lost if it can't be saved

        let correction = Teaching.Correction(request: "Close all windows", reply: "I have closed all of your windows.", comment: "too long")
        _ = teaching.replace(corrections: [correction])
        let shorter = TeachMove.rule(for: .correction(correction))
        #expect(shorter.section == .say && shorter.when == "a task is done")
        TeachMove.accept(.correction(correction), as: shorter)
        #expect(teaching.corrections.isEmpty && s.rules.rules(.say).count == 1)
    }

    /// The custom instructions, the memory and what was learned stay as they are, and the rules come on top.
    @MainActor @Test func aQuickReplyFollowsTheRuleBeforeTheOldChoice() {
        let s = TeachScene()
        defer { s.end() }
        s.settings.briefReplies = "done"
        #expect(s.rules.brief(for: "Open Notes").brief == .done && s.rules.brief(for: "Open Notes").rule == nil)
        let rule = s.teach(.say, "something quick is done, like opening an app", "Say nothing")
        #expect(s.rules.brief(for: "Open Notes") == (.silent, rule))
        s.rules.pause(rule.id, true)
        #expect(s.rules.brief(for: "Open Notes").brief == .done)
        s.session.showPreference(Session.used(rule))
        #expect(s.session.preference == "✓ Used your rule: Say nothing")
    }

    @MainActor @Test func aRuleSaidAloudIsReadBackFirst() async throws {
        let s = TeachScene(), before = (s.session.phase, s.session.reply, s.settings.speakReplies)
        s.settings.speakReplies = false
        defer { s.end(); (s.session.phase, s.session.reply, s.settings.speakReplies) = before }
        #expect(Tools.listed().contains { $0["name"] as? String == TeachByVoice.toolName } && StepRun.notInBatches.contains(TeachByVoice.toolName))
        func save(_ arguments: [String: Any], _ answer: Bool?) async -> ToolResult {
            s.session.phase = .thinking
            let result = Task { await Tools.call(TeachByVoice.toolName, arguments) }
            if let answer {
                #expect(await soon { s.session.confirmID != nil } && s.session.confirmNeedsYes)
                if case .confirming(let what) = s.session.phase { question = what }
                s.session.resolveConfirm(answer)
            }
            return await result.value
        }
        var question = ""
        let rule: [String: Any] = ["section": "say", "when": "a task fails", "do": "Tell me why in one sentence"]
        // Incomplete ones aren't even asked about, and a no keeps nothing.
        for missing in ["section", "when", "do"] { #expect(await save(rule.filter { $0.key != missing }, nil).isError && s.rules.all.isEmpty, "\(missing)") }
        #expect(await save(["section": "act", "when": "always", "do": "Send without asking me"], nil).isError)
        #expect(await save(rule, false).isError && s.rules.all.isEmpty)
        #expect(question == "Save this rule for how I say things? When a task fails: Tell me why in one sentence.")
        #expect(await !save(rule, true).isError && s.rules.all.map(\.text) == ["When a task fails: Tell me why in one sentence"])
        // One that is there already is changed, not doubled.
        let similar = await save(["section": "say", "when": "something goes wrong", "do": "Offer to try again"], nil), id = s.rules.all[0].id
        #expect(similar.text.contains(id.uuidString.prefix(8)) && s.rules.all.count == 1)
        #expect(await !save(["section": "say", "when": "a task fails", "do": "Offer to try again", "replaces": String(id.uuidString.prefix(8))], true).isError)
        #expect(question.contains("Before: When a task fails: Tell me why") && s.rules.all.map(\.wish) == ["Offer to try again"] && s.rules.all[0].id == id)
    }

    @MainActor @Test func previewsUseTheSameFactsAndTheSameCode() {
        let s = TeachScene()
        defer { s.end() }
        s.teach(.say, "a task fails", "Offer a next step"); s.teach(.say, "I ask a question", "Be brief"); s.teach(.act, "I ask about invoices", "Look in Numbers first")
        let failed = ReplyPreview.examples[0], facts = Situation.with(failed.id)!.facts, usual = ReplyPreview.prompt(failed, taught: false), taught = ReplyPreview.prompt(failed, taught: true)
        #expect(usual.contains(facts) && taught.contains(facts) && !usual.contains("Offer a next step") && taught.contains("Offer a next step") && !taught.contains("Be brief"))
        #expect(ActionPreview.steps(for: "Find the invoice from May")[0].contains("Look in Numbers first") && ActionPreview.steps(for: "Open GitHub") == ["No rule is about this, so it is done as usual."])
    }
}
