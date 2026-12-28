import Foundation
import Testing
@testable import Aurafall

@Test func aDesktopPauseKeepsFollowingTheOriginalTurn() {
    func sample(_ generating: Bool, _ attention: AgentAlert.Attention? = nil, answered: Bool = false, question: Bool = false) -> ChatProgress.Sample {
        .init(conversation: "Rome", generating: generating, responseControls: answered ? 1 : 0,
              turns: [.init(said: 1, answered: answered, replyQuestion: question)], attention: attention)
    }
    var watch = ChatProgress(baseline: .init(conversation: "Rome", generating: false, responseControls: 0))
    #expect(watch.check(sample(true), at: .seconds(1)) == .pending)
    #expect(watch.check(sample(false, .question), at: .seconds(2)) == .needsInput(.question))
    #expect(watch.check(sample(false, .question), at: .seconds(120)) == .pending)
    #expect(watch.check(sample(true), at: .seconds(124)) == .pending)
    #expect(watch.check(sample(false, .approval), at: .seconds(126)) == .needsInput(.approval))
    #expect(watch.check(sample(false, answered: true), at: .seconds(129)) == .pending)
    #expect(watch.check(sample(false, answered: true), at: .seconds(131)) == .finished)
    #expect(!watch.completedWithQuestion)

    watch = ChatProgress(baseline: .init(conversation: "Rome", generating: false, responseControls: 0))
    #expect(watch.check(sample(true), at: .seconds(1)) == .pending)
    #expect(watch.check(sample(false, answered: true, question: true), at: .seconds(2)) == .pending)
    #expect(watch.check(sample(false, answered: true, question: true), at: .seconds(4)) == .finished)
    #expect(watch.completedWithQuestion)
}

@Test func anOrcaReceiptSeparatesPromptsFromCompletion() throws {
    for (block, expected) in [("question", AgentAlert.Attention.question), ("permission", .approval)] {
        let json = #"{"status":"timed_out","stage":"turn_running","blockedOn":"\#(block)"}"#
        let check = try JSONDecoder().decode(OrcaChats.Check.self, from: Data(json.utf8))
        #expect(check.attention == expected && check.terminal == nil)
    }
    let timeout = try JSONDecoder().decode(OrcaChats.Check.self, from: Data(#"{"status":"timed_out","stage":"turn_running"}"#.utf8))
    #expect(timeout.attention == nil && timeout.terminal == nil)
}

private func result(_ samples: [(String, Bool, Int, Double)], from baseline: (String, Int)) -> ChatProgress.Result {
    var progress = ChatProgress(baseline: .init(conversation: baseline.0, generating: false, responseControls: baseline.1))
    for (chat, generating, controls, second) in samples {
        let next = progress.check(.init(conversation: chat, generating: generating, responseControls: controls), at: .seconds(second))
        if next != .pending { return next }
    }
    return .pending
}

// Both recorded in the real apps on 2026-12-27.
@Test func aNewClaudeChatFinishesAlthoughItsTitleChangesTwice() {
    #expect(result([("Claude", true, 0, 4.4), ("Haiku about rain - Claude", true, 0, 5.3), ("Haiku about rain - Claude", false, 1, 5.9),
                    ("Haiku about rain - Claude", false, 1, 6.3)], from: ("New session - Claude", 0)) == .finished)
}

@Test func aNewChatGPTChatFinishesAlthoughItsTitleChangesTwice() {
    #expect(result([("ChatGPT", true, 0, 4.2), ("Write a haiku about rain", true, 0, 4.6), ("Rain haiku writing", true, 0, 6.5),
                    ("Rain haiku writing", false, 0, 6.7), ("Rain haiku writing", false, 1, 7), ("Rain haiku writing", false, 1, 7.4)], from: ("ChatGPT", 0)) == .finished)
}

@Test func aChatFinishesOnlyAfterGeneratingAndShowingItsResponse() {
    #expect(result([("A", true, 3, 1), ("A", false, 4, 3), ("A", false, 4, 5)], from: ("A", 3)) == .finished)
    // One quiet reading can be a pause between steps.
    #expect(result([("A", true, 3, 1), ("A", false, 4, 3), ("A", true, 4, 5)], from: ("A", 3)) == .pending)
    // Never seen generating: nothing to announce as finished.
    #expect(result([("A", false, 4, 1), ("A", false, 4, 3), ("A", false, 4, 5)], from: ("A", 3)) == .pending)
    #expect(result([("A", false, 4, 1), ("A", false, 4, 181)], from: ("A", 3)) == .unconfirmed)
    // Claude Code's sent message has a copy button of its own.
    #expect(result([("A - Claude Code", true, 4, 1), ("A - Claude Code", false, 4, 3), ("A - Claude Code", false, 4, 24)], from: ("A - Claude Code", 3)) == .unconfirmed)
}

@MainActor @Test func aSecondTryAtSendingIsStillTracked() {
    let idle = ChatProgress.Sample(conversation: "A", generating: false, responseControls: 1)
    let busy = ChatProgress.Sample(conversation: "A", generating: true, responseControls: 1)
    #expect(ChatWatch.start(over: nil, seeing: idle) == .fresh)
    #expect(ChatWatch.start(over: false, seeing: idle) == .fresh)
    // The first try went through late, so what waits for it must stay.
    #expect(ChatWatch.start(over: false, seeing: busy) == .keepCurrent)
    for (answering, sample) in [(true, idle), (true, busy), (nil, busy), (nil, nil)] as [(Bool?, ChatProgress.Sample?)] {
        guard case .refuse = ChatWatch.start(over: answering, seeing: sample) else { Issue.record("should refuse"); continue }
    }
}

@Test func openingAnotherChatWaitsForTheUserToComeBack() {
    let looked: [(String, Bool, Int, Double)] = [("A", true, 3, 1), ("B", false, 9, 3), ("B", false, 9, 5)]
    #expect(result(looked, from: ("A", 3)) == .pending)
    #expect(result(looked + [("A", false, 4, 60), ("A", false, 4, 62)], from: ("A", 3)) == .finished)
    #expect(result(looked + [("B", false, 9, 700)], from: ("A", 3)) == .unconfirmed)
    #expect(result([("New", true, 0, 1), ("Old chat", false, 9, 3), ("Old chat", false, 9, 5)], from: ("New", 0)) == .pending)
}

@Test func theChatMayBeOpenedAfterTrackingBegan() {
    #expect(result([("New", false, 0, 2), ("New", true, 0, 4), ("Rain", true, 0, 5), ("Rain", false, 1, 6), ("Rain", false, 1, 7)], from: ("Old chat", 9)) == .finished)
    #expect(result([("B", false, 5, 2), ("B", true, 5, 4), ("B", false, 6, 6), ("B", false, 6, 7)], from: ("A", 2)) == .finished)
}

private func followed(_ samples: [(String, Bool, [(Int, Bool)], Double)], from baseline: [(Int, Bool)]) -> ChatProgress.Result {
    func sample(_ title: String, _ generating: Bool, _ turns: [(Int, Bool)]) -> ChatProgress.Sample {
        .init(conversation: title, generating: generating, responseControls: 0, turns: turns.map { .init(said: $0.0, answered: $0.1) })
    }
    var progress = ChatProgress(baseline: sample("Haiku", false, baseline))
    for (title, generating, turns, second) in samples {
        let next = progress.check(sample(title, generating, turns), at: .seconds(second))
        if next != .pending { return next }
    }
    return .pending
}

// Claude renamed a chat with earlier messages while it was researching.
@Test func aSentMessageIsFollowedThroughAnyTitle() {
    let before = [(1, true), (2, true)]
    #expect(followed([("Haiku", true, before + [(3, false)], 2), ("Haiku and history", true, before + [(3, false)], 40),
                      ("Haiku and history", false, before + [(3, true)], 90), ("Haiku and history", false, before + [(3, true)], 92)], from: before) == .finished)
    // The answer before it is complete, but says nothing about this one.
    #expect(followed([("Haiku", true, before + [(3, false)], 2), ("Haiku", false, before + [(3, false)], 4), ("Haiku", false, before + [(3, false)], 6)], from: before) == .pending)
    #expect(followed([("Haiku", true, before + [(3, false)], 2), ("Haiku", false, before + [(3, false)], 4), ("Haiku", false, before + [(3, false)], 25)], from: before) == .unconfirmed)
    // Another chat, then back; and a later message typed by hand.
    #expect(followed([("Haiku", true, before + [(3, false)], 2), ("B", false, [(9, true)], 4), ("B", false, [(9, true)], 60)], from: before) == .pending)
    #expect(followed([("Haiku", true, before + [(3, false)], 2), ("B", false, [(9, true)], 4), ("Haiku", true, before + [(3, true), (4, false)], 60),
                      ("Haiku", true, before + [(3, true), (4, false)], 62)], from: before) == .finished)
    // Still answering an earlier message: the sent one isn't there yet.
    #expect(followed([("Haiku", true, before, 2), ("Haiku", false, before, 4)], from: before) == .pending)
}

@Test func onlyTheAnswersOwnButtonsCount() {
    for label in ["Stop", "Stop generating", "Stop response", "停止生成"] { #expect(ChatButtons.meansGenerating(label)) }
    for label in ["Stop sharing", "Stop speaking", "Stop tasks and update", "停止朗读"] { #expect(!ChatButtons.meansGenerating(label)) }
    #expect(ChatButtons.endsResponse("Copy") && !ChatButtons.endsResponse("Copy message") && !ChatButtons.endsResponse("Copy table"))
}

@Test func orcaOutcomesAreNotGuessed() throws {
    func outcome(_ json: String) throws -> AgentAlert.Outcome? { try JSONDecoder().decode(OrcaChats.Check.self, from: Data(json.utf8)).terminal }
    #expect(try outcome(#"{"status":"timed_out"}"#) == nil)
    #expect(try outcome(#"{"status":"done","outcome":"success"}"#) == .finished)
    #expect(try outcome(#"{"status":"done","outcome":"failure"}"#) == .failed)
    #expect(try outcome(#"{"status":"done","outcome":"cancellation"}"#) == .cancelled)
    #expect(try outcome(#"{"status":"done"}"#) == .unconfirmed)
    #expect(try outcome(#"{"status":"unproven","reason":"unread"}"#) == nil)
    #expect(try outcome(#"{"status":"unproven","reason":"receipt_unavailable"}"#) == .unconfirmed)
}

@Test func orcasReceiptIsFoundWhereOrcaPutsIt() throws {
    let printed = #"{"id":"x","ok":true,"result":{"status":"accepted","receipt":{"v":1,"kind":"chat","orcaSessionId":"3540ecf3-47c3-4876-b825-81bf5d6b3595","requestId":"0d6f3f0e-6b0d-4b8e-9d4c-3f2a1b0c9d8e","delivery":"admitted_submitted"}}}"#
    let reply = try JSONDecoder().decode(OrcaChats.Response<OrcaChats.Sent>.self, from: Data(printed.utf8))
    #expect(reply.ok && reply.result?.receipt.requestId.uuidString.lowercased() == "0d6f3f0e-6b0d-4b8e-9d4c-3f2a1b0c9d8e")
}

@Test func anUnconfirmedAlertNeverSaysFinished() {
    #expect(AgentAlert(agent: "ChatGPT", place: .desktop, title: "Plan a trip", language: .en, outcome: .unconfirmed).text
            == "I couldn't confirm whether ChatGPT in the desktop app finished the task “Plan a trip”.")
    #expect(AgentAlert(agent: "DeepSeek", place: nil, title: "写诗", language: .zh, outcome: .finished).text == "DeepSeek 已完成任务“写诗”。")
}
