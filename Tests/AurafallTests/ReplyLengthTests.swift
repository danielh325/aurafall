import Foundation
import Testing
@testable import Aurafall

private struct Dice: RandomNumberGenerator {   // SplitMix64, so every run is the same
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

@Test func onlyJudgementsOfTheReplyTeachItsLength() {
    for text in ["Too long", "That was too long", "way too much detail", "太长了", "太啰嗦了", "有点详细"] { #expect(ReplyLength.verdict(text) == .tooLong, "\(text)") }
    for text in ["Too short", "that was too vague", "太短了", "太简单了"] { #expect(ReplyLength.verdict(text) == .tooShort, "\(text)") }
    for text in ["Next time just say done", "下次说短一点", "The line is too long, wrap it", "太长的文件都删掉", "perfect", "from now on be brief"] { #expect(ReplyLength.verdict(text) == nil, "\(text)") }
}

@Test func aClearInstructionIsFollowedAndNotTriedOut() {
    for rule in ["Keep replies short", "- Keep all replies short", "Always answer in one sentence", "Next time be brief", "From now on, be more detailed", "Reply in at most ten words, never in long sentences", "以后说短一点", "回复要简短", "每次回答都详细一点"] {
        #expect(ReplyLength.isInstruction(rule), "\(rule)")
    }
    for rule in ["Email summaries: one sentence, details only if asked", "“浏览器”指 Chrome", "Use Chrome, not Safari", "Too long", "My project is in ~/code/app", "When I ask about the weather, be brief", "- When summarizing emails or content, give only a very brief gist and wait to be asked for details", "Reply in Chinese when they speak Chinese", ""] {
        #expect(!ReplyLength.isInstruction(rule), "\(rule)")
    }
    for request in ["Explain briefly why the build failed", "Tell me in two sentences what this page says", "详细说说这个错误", "用一句话解释"] { #expect(ReplyLength.mentionsLength(request), "\(request)") }
    for request in ["Open Safari", "Why is it slow?", "打开浏览器", "How do I export this?"] { #expect(!ReplyLength.mentionsLength(request), "\(request)") }
}

@MainActor @Test func questionsAndTasksAreToldApart() {
    for text in ["Why is it slow?", "what does this error mean", "Can you explain this page", "这个是什么", "今天星期几？", "为什么打不开"] { #expect(ReplyLength.situation(of: text) == .question, "\(text)") }
    for text in ["Open Safari", "Send Sam the file", "打开浏览器", "Can you close this window"] { #expect(ReplyLength.situation(of: text) == .task, "\(text)") }
}

extension SharedAgentTests {
    /// A learner with a log of its own and dice that always fall the same way.
    @MainActor private final class Bench {
        let learner = ReplyLength(), before = (AppSettings.shared.logReactions, AppSettings.shared.learnReplyLength, AppSettings.shared.replyLengthSince, AppSettings.shared.replyLengthShown)
        var log: [ReactionLog.Entry] = [], dice: Dice
        init(seed: UInt64 = 1) {
            dice = Dice(state: seed)
            (AppSettings.shared.logReactions, AppSettings.shared.learnReplyLength, AppSettings.shared.replyLengthSince, AppSettings.shared.replyLengthShown) = (true, true, 0, [:])
            learner.entries = { [unowned self] in log }
            learner.rules = { [] }
            learner.random = { [unowned self] in roll() }
        }
        func roll() -> Double { Double.random(in: 0..<1, using: &dice) }
        func end() { (AppSettings.shared.logReactions, AppSettings.shared.learnReplyLength, AppSettings.shared.replyLengthSince, AppSettings.shared.replyLengthShown) = before }
        func said(_ words: String, about choice: ReplyLength.Choice, by: String = "rules") {
            var entry = ReactionLog.Entry(time: Date(timeIntervalSince1970: 1_800_000_000), lang: .en, from: "phone", request: "x", front: nil, model: "m")
            entry.reply = choice
            entry.said = [.init(reaction: Reaction.read(words)!, words: words, at: entry.time, counts: true, by: by)]
            log.append(entry)
        }
        /// Someone who wants `wanted`, says so about 1 in 6 replies that are off, praises 1 in 8 that are right, and is misunderstood 1 time in 10.
        func live(wanting wanted: ReplyLength.Length, for count: Int) -> (off: Int, usualOff: Int) {
            var off = 0
            for _ in 0..<count {
                guard let choice = learner.choose(for: "Open Safari") else { continue }
                learner.gave(choice, on: "2027-01-15", keeping: "2026-10-01")
                let gap = choice.length.rawValue - wanted.rawValue
                if gap != 0 { off += 1 }
                let isWrongWay = roll() < 0.1
                if gap != 0, roll() < 1 / 6 { said((gap > 0) != isWrongWay ? "Too long" : "Too short", about: choice) } else if gap == 0, roll() < 1 / 8 { said(isWrongWay ? "Too long" : "Perfect", about: choice) }
            }
            return (off, wanted == .normal ? 0 : count)
        }
    }

    @MainActor @Test func itStartsAsItIsAndTriesOneInTen() {
        let bench = Bench()
        defer { bench.end() }
        var counts: [ReplyLength.Length: Int] = [:]
        for _ in 0..<4000 {
            let choice = bench.learner.choose(for: "Open Safari")!
            #expect(choice.chance == (choice.length == .normal ? 0.9 : 0.05) && choice.preferred == .normal && choice.side == nil)
            counts[choice.length, default: 0] += 1
        }
        #expect((3520...3680).contains(counts[.normal]!) && (150...250).contains(counts[.short]!) && (150...250).contains(counts[.detailed]!))
        #expect(ReplyLength.note(.init(situation: .task, length: .normal, chance: 0.9, preferred: .normal)) == nil && ReplyLength.note(nil) == nil)   // exactly as without it
        #expect(bench.learner.choose(for: "Explain it briefly") == nil)
        bench.learner.rules = { ["Always answer in one sentence"] }
        #expect(bench.learner.choose(for: "Open Safari") == nil)
        AppSettings.shared.learnReplyLength = false
        bench.learner.rules = { [] }
        #expect(bench.learner.choose(for: "Open Safari") == nil)
    }

    @MainActor @Test func twoClearWordsChangeItAndOneDoesNot() {
        let bench = Bench()
        defer { bench.end() }
        let usual = ReplyLength.Choice(situation: .task, length: .normal, chance: 0.9, preferred: .normal)
        bench.said("Too long", about: usual)
        #expect(bench.learner.preferred(.task) == .normal)
        bench.said("Too long", about: usual, by: "claude")   // what Claude judged never teaches it
        #expect(bench.learner.preferred(.task) == .normal && bench.learner.reactions(.task) == 1)
        bench.said("太长了", about: usual)
        #expect(bench.learner.preferred(.task) == .short && bench.learner.preferred(.question) == .normal)
        // Taken back, or misunderstood: it is as if it had never been said.
        bench.log[2].said[0].isUndone = true
        #expect(bench.learner.preferred(.task) == .normal)
        (bench.log[2].said[0].isUndone, bench.log[2].said[0].isRight) = (nil, false)
        #expect(bench.learner.preferred(.task) == .normal)
        bench.log[2].said[0].isRight = nil
        #expect(bench.learner.preferred(.task) == .short)
        // From then on 1 in 4 stay as before, to compare, and nothing jumps from short to detailed.
        #expect(ReplyLength.chances(.short, isSettled: false) == [.short: 0.75, .normal: 0.25] && ReplyLength.chances(.short, isSettled: true) == [.short: 0.9, .normal: 0.1])
        for _ in 0..<50 { let choice = bench.learner.choose(for: "Open Safari")!; #expect(choice.side == (choice.length == .short ? .learned : .before) && choice.length != .detailed) }
        bench.learner.startAgain()
        AppSettings.shared.replyLengthSince = 1_900_000_000
        #expect(bench.learner.preferred(.task) == .normal && bench.learner.reactions(.task) == 0)
    }

    /// Phase 2: practice with pretend users, before it meets the real one.
    @MainActor @Test func itFindsWhatPretendUsersWant() {
        for wanted in ReplyLength.Length.allCases {
            var right = 0, off = 0, usual = 0
            for seed in 1...40 as ClosedRange<UInt64> {
                let bench = Bench(seed: seed)
                defer { bench.end() }
                let lived = bench.live(wanting: wanted, for: 300)
                (off, usual) = (off + lived.off, usual + lived.usualOff)
                if bench.learner.preferred(.task) == wanted { right += 1 }
            }
            print("LENGTH\twants \(wanted)\tfound by \(right) of 40\treplies of the wrong length \(off * 100 / 12_000)%, always as usual \(usual * 100 / 12_000)%")
            #expect(right >= 34)
            #expect(wanted == .normal ? off < 12_000 * 25 / 100 : off < usual * 55 / 100)
        }
    }

    /// Phase 3: is it better than always as usual?
    @MainActor @Test func theComparisonIsFairAndCanTakeItBack() {
        let bench = Bench()
        defer { bench.end() }
        let usual = ReplyLength.Choice(situation: .task, length: .normal, chance: 0.9, preferred: .normal)
        #expect(bench.learner.comparison(.task) == nil)
        bench.said("Too long", about: usual)
        bench.said("Too long", about: usual)
        #expect(bench.learner.comparison(.task) == .tooEarly(learned: 0, before: 0))
        let learned = ReplyLength.Choice(situation: .task, length: .short, chance: 0.75, preferred: .short, side: .learned), before = ReplyLength.Choice(situation: .task, length: .normal, chance: 0.25, preferred: .short, side: .before)
        for _ in 0..<300 { bench.learner.gave(learned, on: "2027-01-15", keeping: "2026-10-01") }
        for _ in 0..<100 { bench.learner.gave(before, on: "2027-01-15", keeping: "2026-10-01") }
        #expect(bench.learner.comparison(.task) == .noDifference)
        for _ in 0..<20 { bench.said("Too long", about: before) }
        #expect(bench.learner.comparison(.task) == .better)
        // Short is complained about far more, but still scores best because of older words: then the usual length comes back.
        bench.log.removeLast(20)
        for n in 0..<60 { bench.said(n % 2 == 0 ? "Too long" : "Perfect", about: learned) }
        for _ in 0..<30 { bench.said("Too long", about: usual) }
        #expect(bench.learner.scores(.task)[.short]! > bench.learner.scores(.task)[.normal]!)
        #expect(bench.learner.preferred(.task) == .normal)
        // Days older than the log are dropped.
        bench.learner.gave(learned, on: "2027-05-01", keeping: "2027-02-01")
        #expect(AppSettings.shared.replyLengthShown.values.reduce(0, +) == 1)
    }
}

@Test func anAlertSaysWhichClaudeItIsAbout() {
    func text(_ place: AgentAlert.Place?, _ language: Language = .en, _ agent: String = "Claude") -> String { AgentAlert(agent: agent, place: place, title: "Lid question", language: language, outcome: .finished).text }
    #expect(text(.desktop) == "Claude in the desktop app finished the task “Lid question”.")
    #expect(text(.orca("Jarvis main")) == "Claude in Orca, Jarvis main, finished the task “Lid question”.")
    #expect(text(.background) == "Claude in the background finished the task “Lid question”.")
    #expect(text(nil, .en, "DeepSeek Harness") == "DeepSeek Harness finished the task “Lid question”.")
    #expect(text(.desktop, .zh) == "桌面应用里的 Claude 已完成任务“Lid question”。")
    #expect(text(.orca("Jarvis main"), .zh) == "Orca（Jarvis main）里的 Claude 已完成任务“Lid question”。")
}

@Test func spokenAlertsOmitClippedTitlesAndRecognizeDirectClarifications() {
    for title in ["Trip to Ro…", "“Trip to Ro...”", "Short…tail", String(repeating: "量", count: 57)] {
        let alert = AgentAlert(agent: "Claude", place: .desktop, title: title, language: .en, outcome: .needsInput(.question))
        #expect(alert.text == "Claude in the desktop app has a question for you.")
        let finished = AgentAlert(agent: "Claude", place: .desktop, title: title, language: .en, outcome: .finished)
        #expect(finished.text == "Claude in the desktop app finished the task.")
    }
    let chinese = AgentAlert(agent: "Claude", place: .orca(""), title: "旅行计划", language: .zh, outcome: .needsInput(.approval))
    #expect(chinese.text == "Orca 里的 Claude 在等你批准，任务是“旅行计划”。")
    #expect(chinese.spoken([.init(agent: "Claude", place: .orca(""), title: "旅行计划", phone: nil)]) == chinese.text)
    #expect(AgentAlert.Attention.inReply("I found both files. Could you clarify which one you mean?") == .question)
    #expect(AgentAlert.Attention.inReply("可以请你确认使用哪个文件吗？") == .question)
    #expect(AgentAlert.Attention.inReply("Why does it work? Here is the explanation.") == nil)
    #expect(AgentAlert.Attention.inReply("Would you like me to explain this further?") == nil)
}

@Test func anAlertMentionsWhatIsStillRunning() {
    let alert = AgentAlert(agent: "Claude", place: .desktop, title: "Lid question", language: .en, outcome: .finished)
    let orca = AgentAlert.Ongoing(agent: "Claude", place: .orca("Jarvis main"), title: "Lid question", phone: nil), job = AgentAlert.Ongoing(agent: "Codex", place: .background, title: "Tests", phone: nil)
    #expect(alert.spoken([]) == alert.text)
    #expect(alert.spoken([orca]) == "Claude in the desktop app finished the task “Lid question”. Claude in Orca, Jarvis main, is still working on “Lid question”.")
    #expect(alert.spoken([orca, job]) == "Claude in the desktop app finished the task “Lid question”. 2 other tasks are still running.")
    let chinese = AgentAlert(agent: "Claude", place: .desktop, title: "合盖", language: .zh, outcome: .finished)
    #expect(chinese.spoken([orca]) == "桌面应用里的 Claude 已完成任务“合盖”。Orca（Jarvis main）里的 Claude 还在处理“Lid question”。")
    // The Android app drops anything longer than 160, so the longest names and titles have to fit, and what has finished is always there.
    let long = String(repeating: "Information ", count: 12), place = AgentAlert.Place.orca(String(long.prefix(OrcaChats.Chat.longestPlace)))
    for language in [Language.en, .zh] {
        for outcome in [AgentAlert.Outcome.finished, .failed, .cancelled, .unconfirmed] {
            let alert = AgentAlert(agent: "Claude", place: place, title: long, language: language, outcome: outcome)
            for ongoing in [[], [AgentAlert.Ongoing(agent: "Claude", place: place, title: long, phone: nil)], Array(repeating: orca, count: 5)] {
                let spoken = alert.spoken(ongoing)
                #expect(spoken.utf16.count <= 160 && spoken.hasPrefix(alert.text), "\(spoken.utf16.count): \(spoken)")
            }
        }
    }
    // What the phone reads has not changed, so any version of its app can play it.
    #expect(Set(alert.json([orca]).keys) == ["id", "text", "lang"])
}

extension SharedAgentTests {
    /// From a request on the phone to the length of the next reply, through everything in between.
    @MainActor @Test func tooLongOnThePhoneTeachesTheLength() async throws {
        let scene = try await PhoneScene(), log = ReactionLog.shared, learner = ReplyLength.shared, settings = scene.settings, teaching = Teaching.shared
        let random = learner.random, rules = learner.rules
        defer { (learner.random, learner.rules) = (random, rules); log.deleteAll(); settings.logReactions = false; log.applySetting(); (settings.replyLengthSince, settings.replyLengthShown) = (0, [:]); scene.end() }
        (settings.logReactions, settings.learnReplyLength, settings.replyLengthSince) = (true, true, 0)
        learner.rules = { [] }
        learner.random = { 0.5 }   // the preferred length
        log.applySetting()
        let phone = try scene.pair(), corrections = teaching.corrections
        for n in 0..<2 {
            #expect(learner.preferred(.task) == .normal)
            _ = try await scene.say("Make a poem number \(n)", phone.token)
            scene.claudeReplies("I made a long poem about many things, and here is what I thought about while writing it.")
            #expect(try await scene.say("Too long", phone.token).json["status"] as? String == "accepted")
            #expect(scene.session.reply == "Got it.")
        }
        #expect(log.entries.count == 2 && log.entries.allSatisfy { $0.reply?.length == .normal && $0.reply?.chance == 0.9 })
        #expect(teaching.corrections == corrections)   // it teaches the length and doesn't become a rule as well
        #expect(learner.preferred(.task) == .short && learner.preferred(.question) == .normal && ReactionSettings.describe(.task).hasPrefix("Short · 2 reactions"))
        _ = try await scene.say("Make another poem", phone.token)
        scene.claudeReplies("Done.")
        _ = try await scene.say("Perfect", phone.token)
        #expect(log.entries.last?.reply?.length == .short && log.entries.last?.reply?.side == .learned && learner.comparison(.task) == .tooEarly(learned: 1, before: 0))
        // Kept in the log for next time, and gone with it.
        let again = try JSONDecoder().decode(ReactionLog.Entry.self, from: JSONEncoder().encode(log.entries[0]))
        #expect(again == log.entries[0])
        log.judge(log.entries[0].id, 0, isRight: false)
        #expect(learner.preferred(.task) == .normal && teaching.corrections == corrections)
        // An instruction is one, and ends the trying.
        _ = try await scene.say("Next time just say done", phone.token)
        #expect(teaching.corrections.count == corrections.count + 1)
        learner.rules = rules
        _ = try await scene.say("Next time be brief", phone.token)
        #expect(learner.choose(for: "Make a poem") == nil)
        teaching.set("Next time just say done", isKept: false, request: ""); teaching.set("Next time be brief", isKept: false, request: "")
    }

    /// An entry from before this existed can still be read.
    @MainActor @Test func olderLogsStillWork() throws {
        let entry = ReactionLog.Entry(time: Date(timeIntervalSince1970: 1_800_000_000), lang: .en, from: "mac", request: "x", front: nil, model: "m")
        var old = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        old["reply"] = nil
        #expect(try JSONDecoder().decode(ReactionLog.Entry.self, from: JSONSerialization.data(withJSONObject: old)) == entry)
    }

    /// Does the real Claude keep to the length it is asked for? Pretend Mac. Opt-in: AURAFALL_E2E=1 swift test --filter e2eReplyLength
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
    func e2eReplyLength() async throws {
        let session = Session.shared, agent = Agent.shared, settings = AppSettings.shared, mac = PretendMac(), log = ReactionLog.shared, learner = ReplyLength.shared, random = learner.random, rules = learner.rules
        Tools.standIn = { await mac.run($0, $1) }
        (settings.speakReplies, settings.logReactions, settings.learnReplyLength, Agent.sharesScreen) = (false, true, true, false)
        log.deleteAll(); log.applySetting()
        learner.rules = { [] }
        defer { Tools.standIn = nil; (settings.speakReplies, settings.logReactions) = (true, false); (learner.random, learner.rules) = (random, rules); log.deleteAll(); log.applySetting(); agent.interrupt(); Agent.clearHistory(); (session.phase, session.reply, session.transcript) = (.idle, nil, []) }
        if MCPServer.shared.port == 0 { try MCPServer.shared.start() }
        agent.interrupt(); Agent.clearHistory(); (session.phase, session.reply, session.transcript) = (.idle, nil, [])
        agent.prewarm(); await AppControl.waitUntil(60) { !agent.warming }
        var words: [ReplyLength.Length: Int] = [:]
        for (dice, length) in [(0.5, ReplyLength.Length.normal), (0.01, .short), (0.99, .detailed)] {
            learner.random = { dice }
            for request in ["Make a new note that says buy milk", "Why is the sky blue?", "为什么天是蓝的？"] {
                session.submit(request)
                await AppControl.waitUntil(60) { !session.isWorking && !agent.isChecking }
                let reply = session.reply ?? ""
                print("SAYS\t\(length)\t\(request)\t\(reply)")
                #expect(!reply.isEmpty && !["length of", "short reply", "asked to be"].contains(where: reply.lowercased().contains))
                if !request.contains("天") { words[length, default: 0] += reply.split(separator: " ").count }
            }
        }
        #expect(words[.short]! < words[.normal]! && words[.normal]! < words[.detailed]!)
    }
}
