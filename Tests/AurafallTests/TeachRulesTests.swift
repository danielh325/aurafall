import SwiftUI
import Testing
@testable import Aurafall

@MainActor func soon(_ isTrue: () -> Bool) async -> Bool {
    for _ in 0..<500 { if isTrue() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return isTrue()
}

@Test func tabWishesAreUnderstood() {
    for text in ["Use the tab that’s already open", "Use the existing Instagram tab", "Prefer a matching tab that’s already open.", "use the open tab instead of a new tab", "Reuse a tab", "Don't open a new tab", "Go to the open Instagram tab", "用已经打开的标签页"] {
        #expect(TabReuse.wish(in: text) == .reuse, "\(text)")
    }
    for text in ["Open it in a new tab", "Always open a new tab, even if one is already open", "open links in a separate tab", "打开新标签页"] { #expect(TabReuse.wish(in: text) == .new, "\(text)") }
    for text in ["Check my DMs", "Say done", "Open Chrome", "Close the tab", ""] { #expect(TabReuse.wish(in: text) == nil, "\(text)") }
}

@Test func theRightTabIsChosen() {
    let inbox = URL(string: "https://www.instagram.com/direct/inbox/")!
    func tab(_ window: Int, _ index: Int, _ url: String, active: Bool = false) -> TabReuse.Tab { .init(window: window, index: index, isActive: active, title: "T\(window).\(index)", url: url) }
    let news = tab(1, 1, "https://news.example.com/", active: true), feed = tab(1, 2, "https://www.instagram.com/"), chat = tab(1, 3, "https://www.instagram.com/direct/t/17/"), evil = tab(1, 4, "https://instagram.com.evil.net/direct/inbox/")
    func plan(_ tabs: [TabReuse.Tab], _ url: URL = inbox, named: Bool = true, inbox: Bool = true) -> TabReuse.Plan { TabReuse.plan(for: url, among: tabs, namesSite: named, prefersInbox: inbox) }
    #expect(plan([news, evil]) == .open && plan([]) == .open)
    #expect(plan([news, feed, chat]) == .reuse(chat, goesThere: false))   // the inbox before the feed
    #expect(plan([news, feed]) == .reuse(feed, goesThere: true) && plan([news, feed], named: false) == .open)
    #expect(plan([feed, chat], URL(string: "https://instagram.com")!) == .reuse(chat, goesThere: false))
    // A tab in another window is found, and two windows may be two accounts.
    let far = tab(2, 1, "https://www.instagram.com/direct/inbox/")
    #expect(plan([news, far]) == .reuse(far, goesThere: false) && plan([news, chat, far]) == .reuse(far, goesThere: false))
    #expect(plan([tab(1, 2, "https://www.instagram.com/direct/inbox/"), far]) == .ask([tab(1, 2, "https://www.instagram.com/direct/inbox/"), far]))
    // The one in front, of two in a window. A sign-in page only if there is no other.
    #expect(plan([feed, tab(1, 5, "https://www.instagram.com/", active: true)], URL(string: "https://www.instagram.com/")!, inbox: false) == .reuse(tab(1, 5, "https://www.instagram.com/", active: true), goesThere: false))
    #expect(plan([tab(1, 2, "https://www.instagram.com/accounts/login/"), tab(2, 2, "https://www.instagram.com/")]) == .reuse(tab(2, 2, "https://www.instagram.com/"), goesThere: true))
    // Another document isn't replaced, and a search isn't the last one.
    #expect(plan([tab(1, 1, "https://docs.google.com/document/d/a")], URL(string: "https://docs.google.com/document/d/b")!, named: false) == .open)
    #expect(plan([tab(1, 1, "https://www.google.com/search?q=a")], URL(string: "https://www.google.com/search?q=b")!, named: false) == .open)
    #expect(TabReuse.read("*1.1\tA\ttab\thttps://a.com\n 2.13\tB\thttps://b.com\njunk\n") == [.init(window: 1, index: 1, isActive: true, title: "A tab", url: "https://a.com"), .init(window: 2, index: 13, title: "B", url: "https://b.com")])
    #expect(TabReuse.lookup("", of: .chrome) == .tabs([]) && TabReuse.lookup("!\n 2.1\tB\thttps://b.com\n", of: .chrome) == .tabs([.init(window: 2, index: 1, title: "B", url: "https://b.com")]))
    for unreadable in ["!\n", " 1.1tabAtabhttps://a.com\n"] { #expect(TabReuse.lookup(unreadable, of: .chrome) == .blocked("Google Chrome’s tabs couldn't be read")) }
    let two = [tab(1, 1, "a"), tab(2, 1, "b")]
    #expect(TabReuse.pick("The second one", from: two) == two[1] && TabReuse.pick("one", from: two) == two[0] && TabReuse.pick("第二个", from: two) == two[1] && TabReuse.pick("hm", from: two) == nil && TabReuse.pick("four", from: two) == nil)
    #expect(TabReuse.choose("a new one") == .new && TabReuse.choose("the one that's open") == .reuse && TabReuse.choose("bananas") == nil)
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
    /// A clean store, and a browser that is only pretended.
    @MainActor final class TeachScene {
        let rules = TeachRules.shared, settings = AppSettings.shared, session = Session.shared
        var tabs: [TabReuse.Tab] = [], blocked: String?, log: [String] = [], front = "https://news.example.com/", isStuck = false
        init() {
            clean()
            TabReuse.stub = .init(usual: { .chrome }, look: { [unowned self] _ in log.append("look"); return blocked.map { .blocked($0) } ?? .tabs(tabs) },
                                  show: { [unowned self] _, tab in log.append("show \(tab.window).\(tab.index)"); if !isStuck { front = tab.url } },
                                  go: { [unowned self] _, url in log.append("go \(url.absoluteString)"); front = url.absoluteString },
                                  open: { [unowned self] url, _ in log.append("open \(url.absoluteString)"); front = url.absoluteString },
                                  front: { [unowned self] _ in front }, pause: {})
        }
        private func clean() {
            rules.replace(with: [])
            (settings.reportGuide, settings.briefReplies, settings.customInstructions) = ("", "full", "")
            session.showPreference(nil)
            TeachMerge.shared.seen()
        }
        func end() { TabReuse.stub = nil; clean() }
        @discardableResult func teach(_ section: TeachRule.Section, _ when: String, _ wish: String, at: Double = 0) -> TeachRule { rules.save(TeachRule(section: section, when: when, wish: wish), now: Date(timeIntervalSince1970: 1_800_000_000 + at))! }
        func open(_ url: String, _ request: String, mayAsk: Bool = true) async throws -> String? { try await TabReuse.open(URL(string: url)!, request: request, mayAsk: mayAsk) }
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

    @MainActor @Test func anOpenTabIsUsed() async throws {
        let s = TeachScene(), inbox = "https://www.instagram.com/direct/inbox/"
        defer { s.end() }
        #expect(try await s.open(inbox, "Check my Instagram DMs") == nil && s.log.isEmpty)   // nothing taught, so nothing is even looked at
        s.teach(.act, "I ask for my Instagram DMs", "Use the tab that’s already open")
        #expect(try await s.open("https://github.com", "Open GitHub") == nil && s.log.isEmpty)
        // None there.
        #expect(try await s.open(inbox, "Check my Instagram DMs") == "No Instagram tab found · opened one" && s.log == ["look", "open \(inbox)"] && s.session.preference == "No Instagram tab found · opened one")
        // In another window.
        s.log = []
        s.tabs = [.init(window: 1, index: 1, isActive: true, title: "News", url: "https://news.example.com/"), .init(window: 2, index: 4, title: "Instagram", url: inbox)]
        s.front = "https://news.example.com/"
        #expect(try await s.open(inbox, "Check my Instagram DMs") == "Reused an existing Instagram tab" && s.log == ["look", "look", "show 2.4"] && s.session.preference == "Reused an existing Instagram tab")
        // What they say now comes first.
        s.log = []
        #expect(try await s.open(inbox, "Open my Instagram DMs in a new tab") == nil && s.log.isEmpty)
        // It didn't come to the front, so that isn't claimed.
        s.isStuck = true; s.front = "https://news.example.com/"
        #expect(try await s.open(inbox, "Check my Instagram DMs") == "Couldn't switch to the Instagram tab · opened one")
        // Paused, it is as before.
        s.rules.pause(s.rules.all[0].id, true); s.log = []
        #expect(try await s.open(inbox, "Check my Instagram DMs") == nil && s.log.isEmpty)
    }

    @MainActor @Test func itAsksWhereItCantKnow() async throws {
        let s = TeachScene(), inbox = "https://www.instagram.com/direct/inbox/", before = (s.session.phase, s.session.reply, s.settings.speakReplies)
        s.settings.speakReplies = false
        defer { s.end(); (s.session.phase, s.session.reply, s.settings.speakReplies) = before }
        s.teach(.act, "I ask for my Instagram DMs", "Use the tab that’s already open")
        s.tabs = [.init(window: 1, index: 1, title: "Work", url: inbox), .init(window: 2, index: 1, title: "Private", url: inbox)]
        // Not in the middle of a sentence or a quick command: that goes to Claude.
        await #expect(throws: ToolError.self) { _ = try await s.open(inbox, "Check my Instagram DMs", mayAsk: false) }
        #expect(!s.log.contains { $0.hasPrefix("open") || $0.hasPrefix("show") })
        s.session.phase = .thinking
        let told = Task { try await s.open(inbox, "Check my Instagram DMs") }
        #expect(await soon { if case .asking = s.session.phase { true } else { false } } && s.session.reply?.contains("Private") == true)
        s.session.submit("the second one")
        #expect(try await told.value == "Reused an existing Instagram tab" && s.log.last == "show 2.1")
        // The tabs can't be looked at: no new one without a yes.
        (s.blocked, s.log) = ("Chrome didn't answer", [])
        let refused = Task { try await s.open(inbox, "Check my Instagram DMs") }
        #expect(await soon { s.session.confirmID != nil } && s.session.confirmNeedsYes)
        s.session.resolveConfirm(false)
        await #expect(throws: ToolError.self) { _ = try await refused.value }
        #expect(s.log == ["look"])
        let agreed = Task { try await s.open(inbox, "Check my Instagram DMs") }
        #expect(await soon { s.session.confirmID != nil })
        s.session.resolveConfirm(true)
        #expect(try await agreed.value == "Couldn't check for an open Instagram tab · opened one" && s.log == ["look", "look", "open \(inbox)"])
    }

    @MainActor @Test func theMoreSpecificTabRuleWins() async throws {
        let s = TeachScene(), youtube = URL(string: "https://www.youtube.com")!, github = URL(string: "https://github.com")!
        defer { s.end() }
        let general = s.teach(.act, "", "Prefer a matching tab that’s already open", at: -1)
        #expect(s.rules.tab(for: github, in: .chrome, request: "Open GitHub") == .wish(.reuse, general, namesSite: false))
        let video = s.teach(.act, "I open YouTube", "Open it in a new tab")
        #expect(s.rules.tab(for: youtube, in: .chrome, request: "Open YouTube") == .wish(.new, video, namesSite: true) && s.rules.tab(for: github, in: .chrome, request: "Open GitHub") == .wish(.reuse, general, namesSite: false))
        let other = s.teach(.act, "I go to YouTube", "Use the existing tab", at: 1)
        #expect(s.rules.tab(for: youtube, in: .chrome, request: "Open YouTube") == .disagree(other, video))
        s.rules.replace(with: [])
        s.teach(.act, "", "Prefer the Instagram tab that’s already open", at: -1)   // about one site only
        #expect(s.rules.tab(for: github, in: .chrome, request: "Open GitHub") == nil)
        let safari = s.teach(.act, "I use Safari", "Use a tab that’s already open")
        #expect(s.rules.tab(for: github, in: .chrome, request: "Open GitHub") == nil && s.rules.tab(for: github, in: .safari, request: "Open GitHub") == .wish(.reuse, safari, namesSite: false))
    }

    /// The same words by quick command, by Claude's tool, in a routine and while the user is still talking.
    @MainActor @Test func everyWayOfOpeningAPageFollowsTheRule() async throws {
        let s = TeachScene(), before = (s.session.phase, s.session.reply, s.settings.speakReplies, s.session.transcript)
        s.settings.speakReplies = false
        var tools: [String] = []
        Tools.standIn = { name, _ in tools.append(name); return ToolResult(text: name == "front_app" ? "Google Chrome" : "ok") }
        defer { Tools.standIn = nil; Agent.shared.opened = []; s.end(); Agent.shared.interrupt(); Agent.clearHistory(); (s.session.phase, s.session.reply, s.settings.speakReplies, s.session.transcript) = before }
        s.teach(.act, "I open GitHub", "Use the tab that’s already open")
        s.teach(.say, "something quick is done, like opening an app", "Just say “Done.”")
        s.tabs = [.init(window: 2, index: 1, title: "GitHub", url: "https://github.com/acme/shop")]
        (s.session.phase, s.session.reply) = (.idle, nil)
        s.session.submit("Open GitHub")
        #expect(await soon { s.session.phase == .idle && s.session.reply != nil })
        #expect(s.session.reply == "Went to your GitHub tab." && s.session.preference == "Reused an existing GitHub tab" && s.log.last == "show 2.1" && tools.isEmpty, "\(s.session.reply ?? "") \(tools)")
        s.log = []; s.front = ""
        let result = await Tools.call("do_steps", ["steps": [["tool": "open_url", "args": ["url": "https://github.com"]]], "look": false])
        #expect(!result.isError && s.log.last == "show 2.1" && !tools.contains("open_url"), "\(result.text)")
        s.log = []; s.front = ""
        Agent.shared.startOpening([.openURL(URL(string: "https://github.com")!)])
        try await Agent.shared.finishOpening()
        #expect(s.log.last == "show 2.1" && !tools.contains("open_url"))
        // A page nothing was taught about goes the way it always went.
        _ = await Tools.call("open_url", ["url": "https://example.com"])
        #expect(tools.contains("open_url") && s.log.last == "show 2.1")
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
        s.teach(.say, "a task fails", "Offer a next step"); s.teach(.say, "I ask a question", "Be brief"); s.teach(.act, "I ask for my Instagram DMs", "Use the tab that’s open")
        let failed = ReplyPreview.examples[0], facts = Situation.with(failed.id)!.facts, usual = ReplyPreview.prompt(failed, taught: false), taught = ReplyPreview.prompt(failed, taught: true)
        #expect(usual.contains(facts) && taught.contains(facts) && !usual.contains("Offer a next step") && taught.contains("Offer a next step") && !taught.contains("Be brief"))
        func steps(_ state: ActionPreview.State) -> String { ActionPreview.steps(for: "Check my Instagram DMs", state).joined(separator: "\n") }
        #expect(steps(.otherWindow).contains("window 2") && steps(.none).contains("in a new tab") && steps(.several).contains("ask you which") && steps(.blocked).contains("Only after your yes"))
        #expect(ActionPreview.steps(for: "Open GitHub", .none)[0].hasPrefix("No rule") && s.log.isEmpty)   // no browser was looked at
    }
}

/// Reads the tabs of the browsers that are running and shows only how many there are. Changes nothing. Opt-in: AURAFALL_TABS=1 swift test --filter readsRealTabs
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_TABS"] == "1")) func readsRealTabs() {
    for browser in Browser.allCases where !NSRunningApplication.runningApplications(withBundleIdentifier: browser.rawValue).isEmpty {
        for _ in 0..<3 {
            var found = TabReuse.Lookup.tabs([])
            let took = ContinuousClock().measure { found = TabReuse.real.look(browser) }
            switch found {
            case .tabs(let tabs):
                print("TABS \(browser.name): \(tabs.count) in \(Set(tabs.map(\.window)).count) windows, \(tabs.count(where: \.isActive)) in front, \(took)")
                #expect(tabs.allSatisfy { $0.window > 0 && $0.index > 0 } && tabs.count(where: \.isActive) == Set(tabs.map(\.window)).count)
            case .blocked(let why): print("TABS \(browser.name): \(why)")
            }
        }
    }
}
