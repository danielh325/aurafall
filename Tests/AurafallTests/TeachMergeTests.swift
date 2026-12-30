import Foundation
import Testing
@testable import Aurafall

private func say(_ when: String, _ wish: String, _ changed: Double = 0) -> TeachRule { TeachRule(section: .say, when: when, wish: wish, changed: Date(timeIntervalSince1970: changed)) }
private func act(_ when: String, _ wish: String, _ changed: Double = 0) -> TeachRule { TeachRule(section: .act, when: when, wish: wish, changed: Date(timeIntervalSince1970: changed)) }

// MARK: Rules that say the same

@Test func onlyRulesThatSayTheSameAreTheSame() {
    let same: [(TeachRule, TeachRule)] = [
        (say("simple actions", "Reply with just \"Done\"."), say("something quick is done, like opening an app", "Just say “Done.”")),
        (say("a task fails", "Say why in one sentence"), say("something goes wrong", "Just say why in one sentence.")),
        (say("", "Keep it short"), say("always", "Please keep it short.")),
        (act("I ask for my Instagram messages", "Use the open tab"), act("I ask for my Instagram DMs", "use the open tab")),
    ]
    for (a, b) in same { #expect(TeachMerge.isSame(a, b) && TeachMerge.isSame(b, a), "\(a.text) / \(b.text)") }
    let different: [(TeachRule, TeachRule)] = [
        (act("I open a link", "Use Chrome instead of Safari"), act("I open a link", "Use Safari instead of Chrome")),
        (act("closing tabs", "Check each tab first"), act("closing tabs", "Don't check each tab first")),
        (say("a task fails", "Say why"), say("a task is done", "Say why")),
        (say("a task fails", "Say why"), say("", "Say why")),
        (act("I ask for my Instagram messages", "Use the open tab"), act("I ask for my messages", "Use the open tab")),
        (act("I say “Running chats”", "Count them"), act("I say “Finished chats”", "Count them")),
        (say("asked only to open or check a tab", "Just say “Done”; don't summarize."), say("After navigating somewhere", "Just say \"Done\"; don't describe what's on the page.")),
        (say("a task fails", "Say why"), act("a task fails", "Say why")),
        (say("emails that need an answer", "Say how many"), say("emails that need no answer", "Say how many")),
    ]
    for (a, b) in different { #expect(!TeachMerge.isSame(a, b), "\(a.text) / \(b.text)") }
    #expect(TeachMerge.covers(say("", "Keep it short"), say("I ask a question", "Keep it short")) && !TeachMerge.covers(say("I ask a question", "Keep it short"), say("", "Keep it short")))
}

@Test func onlyClearContradictionsAreShown() {
    #expect(TeachMerge.disagree(say("something quick is done", "Say nothing"), say("simple actions", "Just say done")))
    #expect(TeachMerge.disagree(say("I ask a question", "Answer in one sentence"), say("I ask a question", "Answer in detail")))
    #expect(TeachMerge.disagree(act("I ask for GitHub", "Use the tab that's already open"), act("I ask for GitHub", "Always open a new tab")))
    for (a, b) in [(say("I ask a question", "Answer in one sentence"), say("a task fails", "Answer in detail")), (say("I ask a question", "Answer in one sentence"), say("I ask a question", "Be friendly")),
                   (say("a task is done", "Keep it short, without details"), say("a task is done", "Use one sentence"))] { #expect(!TeachMerge.disagree(a, b), "\(a.text) / \(b.text)") }
}

@Test func whatItAsksFirstIsNoRule() {
    for text in ["Always get confirmation before sending messages, even when the user says do it immediately.", "Ask me before deleting files", "发送消息之前先问我"] { #expect(act("", text).problem != nil, "\(text)") }
    for text in ["Messages must be typed in normal font; check for accidental italics before sending.", "Check each tab before closing so nothing else gets closed.", "Confirm the address before sending", "Ask me which account to use"] { #expect(act("", text).problem == nil, "\(text)") }
}

extension SharedAgentTests {
    @MainActor @Test func duplicateRulesBecomeOneAndCanComeBack() throws {
        let rules = TeachRules.shared, merge = TeachMerge.shared
        defer { rules.replace(with: []); merge.seen() }
        rules.replace(with: []); merge.seen()
        let broad = try #require(rules.save(say("a task fails", "Say why"), now: Date(timeIntervalSince1970: 1)))
        let narrow = try #require(rules.save(say("a task on my calendar fails", "Say why."), now: Date(timeIntervalSince1970: 2)))
        #expect(rules.all.map(\.id) == [broad.id] && narrow.id == broad.id)   // the one that counts more often stays, and stands for the other
        let undone = try #require(merge.done.first)
        merge.undo(undone)
        #expect(rules.all.count == 2 && merge.done.isEmpty)
        merge.tidy(); rules.save(say("I ask a question", "Be friendly"))
        #expect(rules.all.count == 3 && merge.done.isEmpty)   // not again
        // Paused ones are left alone, and a contradiction is the user's to decide.
        rules.replace(with: [])
        let paused = try #require(rules.save(say("a task fails", "Say why")))
        rules.pause(paused.id, true)
        rules.save(say("something goes wrong", "Say why"))
        #expect(rules.all.count == 2 && merge.done.isEmpty)
        rules.save(say("I ask a question", "Answer in one sentence")); rules.save(say("I ask a question", "Answer in detail"))
        #expect(rules.all.count == 4)
        let conflict = try #require(merge.conflicts(.say).first)
        #expect(merge.conflicts(.say).count == 1 && merge.conflicts(.act).isEmpty)
        merge.keepBoth(conflict)
        #expect(merge.conflicts(.say).isEmpty)
    }
}
