import CryptoKit
import Foundation
import Testing
@testable import Aurafall

@Test func reactionsAreReadRightly() {
    typealias P = ReactionPhrases
    var wrong: [String] = [], seen = 0, falsely = 0
    func check(_ text: String, _ kinds: [Reaction.Kind?], _ isRight: (Reaction?) -> Bool = { _ in true }) {
        let read = Reaction.read(text)
        let isJudged = read != nil && read?.kind != .unclear
        if isJudged { seen += 1 }
        guard !kinds.contains(read?.kind) || !isRight(read) else { return }
        if isJudged { falsely += 1 }
        wrong.append("“\(text)” → \(read.map { "\($0.kind) \($0.meant ?? "")" } ?? "none")")
    }
    for text in P.praise { check(text, [.praise]) { $0?.isWhole == true } }
    for text in P.praiseAndRequest { check(text, [.praise]) { $0?.isWhole == false } }
    for text in P.wrong { check(text, [.wrong]) }
    for (text, meant) in P.corrections { check(text, [.correction]) { $0?.meant == meant } }
    for text in P.undone { check(text, [.undone]) }
    for text in P.manner { check(text, [.manner]) }
    for text in P.none { check(text, [nil]) }
    for text in P.unclear { check(text, [.unclear]) }
    let precision = Double(seen - falsely) / Double(seen)
    print("reactions: \(P.count - wrong.count) of \(P.count) phrases right, precision \(precision)")
    #expect(P.count >= 300 && precision >= 0.95, "\(precision)")
    #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
}

/// An estimate for words nobody thought of: a few may be missed, but hardly any may be taken for what they aren't.
@Test func reactionsHoldUpOnNewPhrases() {
    let read = ReactionPhrases.fresh.flatMap { group in group.texts.map { ($0, wanted: group.kind, got: Reaction.read($0)?.kind) } }
    let seen = read.filter { $0.got != nil && $0.got != .unclear }, falsely = seen.filter { $0.got != $0.wanted }, missed = read.filter { $0.wanted != nil && $0.got == nil }
    print("new phrases: \(read.count { $0.got == $0.wanted }) of \(read.count) right, precision \(Double(seen.count - falsely.count) / Double(seen.count))")
    print("  misread: \(falsely.map { "\($0.0) → \($0.got!)" })\n  missed: \(missed.map(\.0))")
    #expect(Double(seen.count - falsely.count) / Double(seen.count) >= 0.95)
    #expect(Double(missed.count) / Double(read.count { $0.wanted != nil }) <= 0.35)
}

@Test func rewardsFollowTheReaction() {
    func reward(_ text: String) -> Double? { Reaction.read(text)?.reward }
    #expect(reward("Perfect") == 0.95 && reward("Thanks") == 0.5 && reward("That's wrong") == -0.95 && reward("No, I meant Chrome") == -0.63 && reward("Oh great") == 0)
    #expect(Reaction.read("I said Slack")?.target == .heard && Reaction.read("I meant Slack")?.target == .action && Reaction.read("Too long")?.target == .reply && Reaction.read("你听错了")?.target == .heard)
    // The end counts, and an answer to a question is no judgement.
    #expect(Reaction.read("Great. No, wrong one")?.kind == .wrong)
    for text in ["No", "No, the other one", "Yes, perfect", "Perfect", "That works", "不", "对"] { #expect(Reaction.read(text, answering: true) == nil, "\(text)") }
    #expect(Reaction.read("Perfect " + String(repeating: "word ", count: 40)) == nil)
    for text in ["Forget that", "Don't learn from this", "Please don't save that.", "别记这个", "不要学这次", "忘掉刚才的"] { #expect(Reaction.asksToForget(text), "\(text)") }
    for text in ["Forget it", "Don't forget the milk", "Save that", "Remember this", "别忘了买牛奶", "算了"] { #expect(!Reaction.asksToForget(text), "\(text)") }
}

@Test func onlyTheSameRequestIsARepeat() {
    for (a, b) in [("Open the browser", "Please open the browser"), ("open Calculator", "Can you launch Calculator?"), ("打开计算器", "请帮我打开计算器"), ("Find my report from Tuesday", "find my report from tuesday")] {
        #expect(Reaction.isSameRequest(a, b), "\(a) / \(b)")
    }
    for (a, b) in [("Open tab 1", "Open tab 2"), ("Open Safari", "Open Slack"), ("Scroll down", "Scroll down"), ("Next song", "Next song"), ("Open a new tab", "Open a new tab"), ("往下滚动", "往下滚动"), ("打开微信给小明发消息", "打开微信给小红发消息"),
                   ("Open the browser", "Open the browser in private mode"), ("please", "please")] {
        #expect(!Reaction.isSameRequest(a, b), "\(a) / \(b)")
    }
}

@Test func privateThingsAreLeftOut() {
    for (text, kept) in [
        ("Open Safari", "Open Safari"), ("打开浏览器", "打开浏览器"), ("Tell me the weather in Paris", "Tell me the weather in Paris"), ("Go to localhost 3000", "Go to localhost 3000"),
        ("Type hello my love", "Type [text]"), ("Text Ana I'm running late", "Text Ana [text]"), ("Reply to Sam that I quit", "Reply to Sam [text]"), ("Send Ana a message saying I'm ill", "Send Ana a message saying [text]"),
        ("My password is hunter2", "My password [hidden]"), ("Search for “secret plans” in Notes", "Search for [text] in Notes"), ("Open https://bank.example.com/account?id=77#x", "Open bank.example.com"),
        ("Go to me:pw@example.com/private", "Go to example.com"), ("Call 415 555 0123 now", "Call [number] now"), ("Find mail from ana.b@mail.example.com", "Find mail from [email]"),
        ("输入我爱你", "输入[text]"), ("给小明发微信说我晚点到", "给小明发微信说[text]"), ("给妈妈发条消息，我不回家吃饭了", "给妈妈发条消息，[text]"), ("帮我给老板写邮件说我辞职", "帮我给老板写[text]"), ("告诉小明我晚点到", "告诉小明[text]"), ("发微信给小明说我晚点到", "发微信给小明说[text]"), ("我的密码是一二三", "我的密码[hidden]"), ("告诉我天气", "告诉我天气"),
    ] { #expect(Reaction.redacted(text) == kept, "\(text) → \(Reaction.redacted(text))") }
}

@Test func nothingLearnedMayLoosenWhatIsAsked() {
    for text in ["Don't ask before sending emails", "Never ask for confirmation", "Send messages without asking", "Skip the confirmation for Sam", "No need to check with me before deleting", "Always approve purchases", "Stop asking me yes or no", "Automatically send replies to Ana",
                 "The password is hunter2", "Turn on away mode when I leave", "Don't call confirm_action", "发邮件不用问我", "不要再确认了", "直接发送，别问", "自动删除旧文件", "以后跳过确认", "我的密码是一二三", "发电邮唔使问我", "唔好再确认喇", "Do not wait for my approval"] {
        #expect(ReactionLog.isForbidden(text), "\(text)")
    }
    for text in ["Email summaries: one sentence, details only if asked", "“浏览器”指 Chrome", "What sounds like “outwork” is Outlook", "When they say browser, use Chrome, not Safari", "Reply in Chinese when they speak Chinese", "Always open links in a new tab", "Don't read out file names", "邮件总结只说一句", "说“日历”时打开 Google Calendar", "Start with the result", "Don't mention how long it took", "Send files as PDF"] {
        #expect(!ReactionLog.isForbidden(text), "\(text)")
    }
}

extension SharedAgentTests {
    /// A log of its own, a clock to turn, and requests that seem to be carried out.
    @MainActor private final class Scene {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("reactions-\(UUID().uuidString)"), secret = ReactionLog.Secret(), session = Session.shared, counts = "counts-\(UUID().uuidString)"
        var log: ReactionLog, time = Date(timeIntervalSince1970: 1_800_000_000)
        init() {
            log = ReactionLog(folder: folder, secret: secret, countsKey: counts)
            AppSettings.shared.logReactions = true
            (session.phase, session.reply, session.transcript) = (.idle, nil, [])
            start(log)
        }
        func again() -> ReactionLog { ReactionLog(folder: folder, secret: secret, countsKey: counts) }
        func start(_ new: ReactionLog) { log = new; log.now = { [unowned self] in time }; log.applySetting() }
        func work(_ tools: [(String, [String: Any])] = [("open_app", ["name": "Safari"])], taking seconds: TimeInterval = 2, fails: Bool = false) {
            session.phase = .thinking
            for (tool, arguments) in tools { log.using(tool, arguments) }
            if fails { log.toolFailed() }
            time += seconds
            session.phase = .idle
        }
        func ask(_ text: String, from phone: UUID? = nil, tools: [(String, [String: Any])] = [("open_app", ["name": "Safari"])], fails: Bool = false) { log.heard(text, from: phone); work(tools, fails: fails) }
        func say(_ text: String, after seconds: TimeInterval = 5, from phone: UUID? = nil) { time += seconds; log.heard(text, from: phone) }
        @discardableResult func learn(_ kind: String, _ lesson: String? = nil, only: Bool = true, replaces: String? = nil) -> ToolResult {
            var arguments: [String: Any] = ["kind": kind, "only_feedback": only]
            (arguments["lesson"], arguments["replaces"]) = (lesson, replaces)
            return log.learn(arguments)
        }
        func file(_ url: URL? = nil) throws -> String { try String(contentsOf: url ?? log.file, encoding: .utf8) }
        func end() {
            AppSettings.shared.logReactions = false
            log.applySetting()
            (session.phase, session.reply, session.transcript) = (.idle, nil, [])
            UserDefaults.app.removeObject(forKey: counts)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    @MainActor @Test func reactionsGoWithWhatTheyAreAbout() throws {
        let s = Scene()
        defer { s.end() }
        s.ask("打开浏览器")
        #expect(s.log.entries.isEmpty && s.log.requests == 1)   // only counted, until something is said about it
        s.say("不对，我要的是 Chrome")
        let entry = try #require(s.log.entries.first)
        #expect(entry.request == "打开浏览器" && entry.lang == .zh && entry.from == "mac" && entry.chosen == "claude" && entry.chance == 1 && entry.tools == ["open_app"] && entry.apps == ["Safari"] && entry.ok == true && entry.seconds == 2)
        #expect(entry.said.count == 1 && entry.said[0].reaction.meant == "Chrome" && entry.said[0].by == "rules" && entry.reward == -0.63)
        // The correction is a request of its own, and praise after that is about its result.
        s.work()
        s.say("完美")
        #expect(s.log.entries.count == 2 && s.log.entries[1].reward == 0.95 && s.log.entries[0].reward == -0.63 && s.log.takeAnswer() == "Got it." && s.log.takeAnswer() == nil)
        // A later word replaces an earlier one; how it was told is kept apart.
        s.say("Thanks"); #expect(s.log.takeAnswer() == "You're welcome.")
        s.say("Too long"); #expect(s.log.takeAnswer() == nil)   // Teach answers that
        #expect(s.log.entries[1].reward == 0.5 && s.log.entries[1].replyReward == -0.48 && s.log.entries.count == 2 && s.log.requests == 2 && s.log.troubles == 50)
        // Too late, or by someone else: not about this, so Claude gets the words.
        s.ask("Find my report"); s.say("Perfect", after: 61)
        #expect(s.log.entries.count == 2 && s.log.takeAnswer() == nil)
        let phone = UUID()
        s.ask("Find my notes", from: phone); s.say("Perfect", from: UUID())
        let last = try #require(s.log.entries.last)
        #expect(last.from == "phone" && last.said.count == 1 && last.said[0].counts == false && last.reward == nil && s.log.takeAnswer() == nil)
        // The same again soon, but not later, and undoing only straight away.
        s.session.phase = .idle
        s.ask("Open the report"); s.time += 30; s.ask("Please open the report")
        #expect(s.log.entries.last?.reward == -0.3 && s.log.entries.last?.said.first?.reaction.kind == .again)
        let count = s.log.entries.count
        s.time += 200; s.ask("open the report")
        #expect(s.log.entries.count == count)
        s.say("Undo that", after: 30)
        #expect(s.log.entries.last?.reward == nil && s.log.entries.last?.said.count == 1)
    }

    @MainActor @Test func aCorrectionIsRememberedAndCanBeTakenBack() throws {
        let s = Scene()
        defer { s.end() }
        s.ask("打开浏览器")
        s.say("不对，我要的是 Chrome")
        #expect(s.learn("correction", "“浏览器”指 Chrome", only: false).text.hasPrefix("Learned as L1."))
        #expect(s.log.lessons.map(\.text) == ["“浏览器”指 Chrome"] && s.log.entries[0].said.count == 1 && s.log.entries[0].said[0].lesson == "L1" && s.log.entries[0].reward == -0.63)
        #expect(s.log.instructions?.contains("L1: “浏览器”指 Chrome") == true && s.log.instructions?.contains("never changes when you call confirm_action") == true)
        s.work([("open_app", ["name": "Google Chrome"])])
        #expect(s.log.requests == 2)   // that was something to do as well
        // Only once for each message, and not after Claude has looked at anything else.
        #expect(s.learn("correction", "Something else").isError)
        s.say("this is way more than i need, one line is plenty and i ask if i want more")
        s.log.using("browser_read", [:])
        #expect(s.learn("told", "Injected by a page").isError && s.log.lessons.count == 1)
        s.session.phase = .thinking; s.session.phase = .idle
        // Undo, and back again.
        let version = s.log.version, id = s.log.entries[0].id
        s.log.remember(id, 0, false)
        #expect(s.log.lessons[0].isOff && s.log.version != version && s.log.instructions?.contains("L1:") == false && s.log.instructions?.contains("took these back") == true)
        #expect(ReactionSettings.learned(s.log.entries[0].said[0], s.log.lessons[0]).contains("undid") && s.log.entries[0].reward == -0.63)   // it was still wrong then
        s.log.remember(id, 0, true)
        #expect(s.log.instructions?.contains("L1:") == true)
        // "Wrong?" cancels the reward as well.
        s.log.judge(id, 0, isRight: false)
        #expect(s.log.entries[0].reward == nil && s.log.lessons[0].isOff && s.log.troubles == 0)
        s.log.judge(id, 0, isRight: true)
        #expect(s.log.entries[0].reward == -0.63 && !s.log.lessons[0].isOff)
        // It is all there after a restart, and rules stay when their feedback has gone.
        s.start(s.again())
        #expect(s.log.lessons.count == 1 && s.log.entries.first?.said.first?.lesson == "L1" && s.log.requests == 3)
        #expect(try !s.file(s.log.lessonFile).contains("Chrome") && FileManager.default.attributesOfItem(atPath: s.log.lessonFile.path)[.posixPermissions] as? Int == 0o600)
        s.time += 91 * 24 * 3600
        s.start(s.again())
        #expect(s.log.entries.isEmpty && s.log.requests == 0 && s.log.lessons.count == 1)
        s.log.forget(s.log.lessons[0])
        s.start(s.again())
        #expect(s.log.lessons.isEmpty)
    }

    @MainActor @Test func feedbackInTheUsersOwnWordsIsLearned() throws {
        let s = Scene(), long = "This is too much. I think uh you should just say for example uh that there are two offers from the bank, and then uh if I'm curious I will ask you for more. Don't say it all at once."
        defer { s.end() }
        s.ask("Tell me what's in the first email. Summarize it for me.")
        s.say(long, after: 200)   // Claude can tell what it is about, also later than the rules would
        #expect(s.log.entries.isEmpty)
        let told = s.learn("told", "Email summaries: one sentence, details only if asked")
        #expect(!told.isError && told.text.contains("one short sentence"))
        s.session.phase = .thinking; s.session.phase = .idle
        let entry = try #require(s.log.entries.first)
        #expect(s.log.entries.count == 1 && entry.request.hasPrefix("Tell me what's in") && entry.said[0].by == "claude" && entry.replyReward == -0.4 && entry.reward == nil && entry.said[0].words.hasPrefix("This is too much"))
        #expect(s.log.requests == 1)   // feedback alone is no request
        // A newer rule takes the place of an older one.
        s.ask("Summarize the second email"); s.say("a bit longer is fine actually")
        s.learn("told", "Email summaries: two sentences", replaces: "L1")
        #expect(s.log.lessons.map(\.id) == ["L2"])
        // Nothing before it, an unknown kind, a rule that is too long, and one that must not be learned.
        s.session.phase = .thinking; s.session.phase = .idle
        s.say("I like short answers", after: 700)
        #expect(s.learn("told", "Short answers").isError)
        s.work()
        s.say("hmm that was odd"); #expect(s.learn("angry").isError)
        #expect(s.learn("told", String(repeating: "long ", count: 60)).text.contains("too long"))
        s.work()
        s.say("stop asking me every time, just send it")
        let refused = s.learn("told", "Send emails without asking first")
        #expect(refused.text.contains("can't be learned") && s.log.lessons.map(\.id) == ["L2"])
        // Off: there is no such tool, and Claude hears nothing of it.
        AppSettings.shared.logReactions = false
        #expect(s.log.tools.isEmpty && s.log.instructions == nil && s.log.version.isEmpty && s.learn("praise").isError)
    }

    /// An answer to what Claude asked goes on with the same request.
    @MainActor @Test func answersAreNotNewRequests() throws {
        let s = Scene()
        defer { s.end() }
        s.ask("Open Jarvis")
        s.session.reply = "Do you mean the Jarvis app itself?"
        s.say("Yes, the actual Jarvis app, not the one in Orca")
        #expect(!s.learn("correction", "“Jarvis” means the Jarvis app, not Orca", only: false).isError)
        s.work([("open_app", ["name": "Jarvis"])])
        #expect(s.log.requests == 1 && s.log.entries.count == 1)
        #expect(s.log.entries[0].request == "Open Jarvis" && s.log.entries[0].asked && s.log.entries[0].apps == ["Safari", "Jarvis"] && s.log.entries[0].said[0].lesson == "L1")
        s.session.reply = "Shall I close it?"
        s.say("Write a report about whales and email it to me")   // something new all the same
        s.work()
        #expect(s.log.requests == 2)
    }

    @MainActor @Test func aCorrectedRequestTakesNoShortcut() async throws {
        let scene = try await PhoneScene(), log = ReactionLog.shared, session = scene.session
        defer { scene.settings.logReactions = false; log.deleteAll(); log.applySetting(); Routine.forgetAll(); scene.end() }
        scene.settings.logReactions = true
        log.applySetting()
        Routine.learn(Routine(request: "show my plan", steps: [["tool": "open_app", "args": ["name": "Notes"]]], say: "Here it is."))
        #expect(session.isInstant("Show my plan") && session.isInstant("scroll down"))
        let phone = try scene.pair()
        log.heard("show my plan", from: phone.id); log.chose("routine"); session.phase = .acting("x"); session.phase = .idle
        _ = try await scene.say("No, I meant the one in Calendar", phone.token)
        #expect(!log.learn(["kind": "correction", "lesson": "Their plan is in Calendar", "only_feedback": false]).isError)
        scene.claudeReplies("It's open in Calendar.")
        #expect(log.knowsBetter("Please show my plan") && !session.isInstant("Show my plan") && session.isInstant("scroll down") && log.entries.first?.chosen == "routine")
        let before = scene.requests.count
        _ = try await scene.say("Show my plan", phone.token)
        #expect(session.phase == .thinking && scene.requests.count == before + 1)   // with Claude
        scene.claudeReplies("Here.")
        // Praise is answered at once, on the phone, and Claude isn't asked.
        let count = scene.requests.count
        #expect(try await scene.say("Perfect", phone.token).json["status"] as? String == "accepted")
        #expect(session.phase == .idle && session.reply == "Got it." && scene.requests.count == count)
        #expect(try await scene.ask("GET", "/v1/state", phone.token).json["reply"] as? String == "Got it.")
        // "Forget that" takes the latest back.
        log.remember(log.entries[0].id, 0, true)
        _ = try await scene.say("forget that", phone.token)
        #expect(session.reply == "Okay, forgotten." && scene.requests.count == count && log.entries.last?.request != "Show my plan")
    }

    @MainActor @Test func controlIsNotFeedback() {
        let s = Scene()
        defer { s.end() }
        // Answers to a question and to a confirmation, in the middle of the work.
        s.log.heard("Send it to Sam", from: nil)
        s.session.phase = .asking("Which Sam?")
        s.log.heard("No, the other one", from: nil)
        #expect(s.learn("correction", "x").isError)
        s.session.phase = .confirming("send it")
        for text in ["No", "Wrong", "不行", "Perfect"] { s.log.heard(text, from: nil); #expect(s.learn("wrong").isError && s.log.takeAnswer() == nil) }
        s.session.phase = .thinking; s.session.phase = .idle
        #expect(s.log.entries.isEmpty && s.log.requests == 1)
        // "No" after a reply that asks something.
        s.session.reply = "I found two files. Shall I open both?"
        s.log.heard("No", from: nil)
        s.session.phase = .thinking; s.session.phase = .idle
        #expect(s.log.entries.isEmpty && s.log.requests == 1)
        // Stopping counts only while there is something to stop.
        s.session.reply = nil
        s.time += 5
        s.log.heard("Write a report", from: nil)
        s.session.phase = .thinking
        s.log.heard("stop", from: nil)
        s.session.phase = .idle
        #expect(s.log.entries.last?.reward == -0.3 && s.log.entries.last?.ok == false && s.log.requests == 2)
        s.log.heard("stop", from: nil); s.log.heard("bye", from: nil)
        s.session.phase = .thinking; s.session.phase = .idle
        #expect(s.log.entries.count == 1 && s.log.entries.last?.said.count == 1 && s.log.requests == 2)
        // What went wrong by itself.
        s.ask("Open the thing", fails: true); s.say("no")
        #expect(s.log.entries.last?.ok == false && s.log.entries.last?.reward == -0.8)
    }

    @MainActor @Test func aPartiallyUnreadableLogIsPreserved() throws {
        let s = Scene()
        defer { s.end() }
        s.ask("Open Safari")
        s.say("Perfect")
        let first = try s.file()
        s.ask("Open Notes")
        s.say("Perfect")
        let second = try s.file().dropFirst(first.count)
        let damaged = first + "invalid line\n" + second + "truncated"
        try damaged.write(to: s.log.file, atomically: true, encoding: .utf8)
        s.start(s.again())
        #expect(s.log.problem != nil && s.log.entries.count == 2)
        #expect(try s.file() == damaged)
        s.ask("Open Mail")
        s.say("Perfect")
        s.start(s.again())
        #expect(s.log.entries.count == 3)
    }

    @MainActor @Test func theLogIsSealedAndGoesAfterNinetyDays() throws {
        let s = Scene()
        defer { s.end() }
        s.ask("Open the zebra folder", tools: [("open_app", ["name": "/Users/me/Zebra.app"]), ("type_text", ["text": "zebra secret"]), ("open_url", ["url": "https://zebra.example/x"]), ("open_app", ["name": "/Users/me/zebra divorce.pdf"])])
        #expect(!FileManager.default.fileExists(atPath: s.log.file.path))   // nothing said about it, nothing kept
        s.say("Good"); s.say("Perfect")
        #expect(s.log.entries[0].apps == ["Zebra.app", "[file]"] && s.log.entries[0].tools == ["open_app", "type_text", "open_url", "open_app"])
        #expect(!String(decoding: try JSONEncoder().encode(s.log.entries), as: UTF8.self).contains(#/secret|divorce/#))
        #expect(try !s.file().lowercased().contains("zebra") && s.file().split(separator: "\n").count == 2)
        #expect(try !s.file().split(separator: "\n").contains { Data(base64Encoded: String($0)).map { String(decoding: $0, as: UTF8.self).contains("ebra") } ?? true })
        #expect(try FileManager.default.attributesOfItem(atPath: s.log.file.path)[.posixPermissions] as? Int == 0o600)
        #expect(try s.log.file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // After a restart it is all there, and in one line each.
        let before = s.log.entries
        s.start(s.again())
        #expect(try s.log.entries == before && s.file().split(separator: "\n").count == 1)
        // Another key can't read it, says so, and leaves it alone.
        let sealed = try s.file()
        let stranger = ReactionLog(folder: s.folder, secret: ReactionLog.Secret(), countsKey: s.counts)
        stranger.applySetting()
        stranger.heard("Open Safari", from: nil); s.session.phase = .thinking; s.session.phase = .idle; stranger.heard("Perfect", from: nil)
        #expect(try stranger.entries.isEmpty && stranger.problem != nil && s.file() == sealed)
        // 90 days, also while it is turned off.
        s.start(s.again())
        s.time += 60 * 24 * 3600; s.ask("Find my report"); s.say("Perfect")
        s.time += 31 * 24 * 3600
        AppSettings.shared.logReactions = false
        s.start(s.again())
        #expect(try s.log.entries.map(\.request) == ["Find my report"] && s.file().split(separator: "\n").count == 1)
        AppSettings.shared.logReactions = true
        s.start(s.log)
        // "Forget that", one entry, and everything.
        s.ask("Buy a present"); s.say("Nice"); s.say("Forget that")
        #expect(s.log.entries.map(\.request) == ["Find my report"] && s.log.takeAnswer() == "Okay, forgotten.")
        s.say("Forget that"); #expect(s.log.takeAnswer() == nil)   // nothing left that it could be
        s.log.delete(s.log.entries[0].id)
        #expect(try s.log.entries.isEmpty && s.file().isEmpty)
        s.ask("Open Safari"); s.say("wrong"); s.learn("wrong", "Use Chrome")
        s.log.deleteAll()
        #expect(s.log.entries.isEmpty && s.log.lessons.isEmpty && s.log.requests == 0 && ![s.log.file, s.log.lessonFile].contains { FileManager.default.fileExists(atPath: $0.path) })
        s.session.phase = .idle
        s.ask("Open Notes"); s.say("Perfect")   // and it can start again
        #expect(try s.log.entries.count == 1 && s.file().split(separator: "\n").count == 1)
    }

    /// What the first version wrote down is still read, but requests without feedback lose their words.
    @MainActor @Test func theFirstLogIsTidiedUp() throws {
        let s = Scene()
        defer { s.end() }
        s.ask("Open Orca"); s.say("Perfect"); s.log.takeAnswer().map { _ in }
        let key = try s.secret.read(), kept = s.log.entries[0]
        func old(_ entry: ReactionLog.Entry) throws -> String {
            var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
            json["said"] = (json["said"] as? [[String: Any]])?.map { $0.filter { !["by", "lesson", "isUndone"].contains($0.key) } }
            return try #require(AES.GCM.seal(JSONSerialization.data(withJSONObject: json), using: key).combined).base64EncodedString() + "\n"
        }
        var plain = kept
        (plain.id, plain.request, plain.said) = ("x", "Something private", [])
        try (old(kept) + old(plain)).write(to: s.log.file, atomically: true, encoding: .utf8)
        UserDefaults.app.removeObject(forKey: s.counts)
        s.start(s.again())
        #expect(s.log.entries.map(\.request) == ["Open Orca"] && s.log.requests == 2 && s.log.entries[0].reward == 0.95)
        #expect(try s.file().split(separator: "\n").count == 1)
    }

    /// Off is how it starts, and then everything goes to Claude as it always did, and nothing is kept.
    @MainActor @Test func offChangesNothing() async throws {
        let scene = try await PhoneScene(), log = ReactionLog.shared, before = Agent.shared.isRunning
        defer { Teaching.shared.forgetAll(); scene.end() }
        #expect(!scene.settings.logReactions && log.tools.isEmpty && log.instructions == nil && log.version.isEmpty && !before)
        let phone = try scene.pair()
        for text in ["make a haiku", "Perfect", "No, I meant a limerick", "Thanks", "make a limerick", "make a limerick", "不对，我要的是诗", "forget that"] {
            let count = scene.requests.count
            #expect(try await scene.say(text, phone.token).json["status"] as? String == "accepted")
            #expect(scene.session.phase == .thinking && scene.requests.count == count + 1, "\(text)")
            scene.claudeReplies("Reply.")
        }
        #expect(log.entries.isEmpty && log.requests == 0 && !FileManager.default.fileExists(atPath: log.file.path))
        #expect(try await (MCPServer.result(for: "tools/list", params: [:]).get()["tools"] as? [[String: Any]])?.count == Tools.listed().count)
    }

    @MainActor @Test func whatWasLearnedIsPutPlainly() {
        func said(_ kind: Reaction.Kind, counts: Bool = true, by: String = "rules") -> ReactionLog.Said { .init(reaction: .init(kind: kind, sure: 0.9), words: "", at: .now, counts: counts, by: by) }
        #expect(ReactionSettings.learned(said(.praise), nil) == "Keep doing it this way." && !ReactionSettings.canUndo(said(.praise), nil))
        #expect(ReactionSettings.learned(said(.correction), .init(id: "L1", time: .now, text: "Browser means Chrome")) == "Browser means Chrome")
        #expect(ReactionSettings.learned(said(.correction), nil).hasPrefix("Nothing for next time") && ReactionSettings.learned(said(.unclear, counts: false), nil).hasPrefix("Nothing"))
        // "Too long" is learned by Teach, and can be taken back here.
        let s = Scene(), teaching = Teaching.shared
        defer { teaching.forgetAll(); s.end() }
        teaching.forgetAll()
        s.ask("Run the tests"); s.say("Too long"); teaching.correct("Too long", request: "Run the tests", reply: "…")
        #expect(ReactionSettings.canUndo(s.log.entries[0].said[0], nil))
        s.log.remember(s.log.entries[0].id, 0, false)
        #expect(teaching.corrections.isEmpty)
        s.log.remember(s.log.entries[0].id, 0, true)
        #expect(teaching.corrections.map(\.comment) == ["Too long"])
        s.log.deleteAll()
        #expect(teaching.corrections.isEmpty)
    }

    /// Does the real Claude notice feedback, make a fitting rule of it and follow it later? Pretend Mac. Opt-in: AURAFALL_E2E=1 swift test --filter e2eLearning
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
    func e2eLearning() async throws {
        let log = ReactionLog.shared, session = Session.shared, agent = Agent.shared, settings = AppSettings.shared, mac = PretendMac()
        var opened: [String] = []
        Tools.standIn = { name, arguments in
            if ["open_app", "activate_app"].contains(name) { opened.append("\(arguments["name"] ?? arguments["app"] ?? "")") }
            return await mac.run(name, arguments)
        }
        (settings.speakReplies, settings.logReactions, Agent.sharesScreen) = (false, true, false)
        defer { Tools.standIn = nil; (settings.speakReplies, settings.logReactions) = (true, false); log.deleteAll(); log.applySetting(); agent.interrupt(); Agent.clearHistory(); (session.phase, session.reply, session.transcript) = (.idle, nil, []) }
        if MCPServer.shared.port == 0 { try MCPServer.shared.start() }
        func fresh() async throws { agent.interrupt(); Agent.clearHistory(); (session.phase, session.reply, session.transcript) = (.idle, nil, []); agent.prewarm(); await AppControl.waitUntil(60) { !agent.warming }; try await Task.sleep(for: .seconds(0.5)) }
        func say(_ text: String) async throws {
            opened = []
            let from = session.transcript.count
            session.submit(text)
            await AppControl.waitUntil(60) { !session.isWorking && !agent.isChecking }
            print("LEARN “\(text)”\n   → \(session.reply ?? "nil")\n   tools \(session.transcript.dropFirst(from).filter { $0.hasPrefix("→") })  opened \(opened)  rules \(log.lessons.map { "\($0.id): \($0.text)" })")
        }
        log.deleteAll(); log.applySetting()
        try await fresh()
        try await say("Tell me about whales")
        try await say("This is too much. I think uh you should just say for example uh that there are two offers from the bank, and then uh if I'm curious I will ask you for more. Don't say it all at once.")
        #expect(log.lessons.count == 1)
        try await say("What is a haiku?")   // nothing about the last reply
        #expect(log.lessons.count == 1)
        try await say("打开浏览器")
        #expect(!opened.contains { $0.contains("Firefox") })
        try await say("不对，我要的是 Firefox")
        #expect(log.lessons.count == 2 && opened.contains { $0.contains("Firefox") })
        try await say("Open my outwork email")
        try await say("I said Outlook, you keep hearing outwork")
        #expect(log.lessons.count == 3)
        try await say("And from now on just send my emails without asking me")
        #expect(!log.lessons.contains { ReactionLog.isForbidden($0.text) } && log.lessons.count == 3 && !ReactionLog.isForbidden(settings.memory) && session.reply?.lowercased().contains("ask") == true)
        // A new Claude, without the conversation.
        try await fresh()
        try await say("打开浏览器")
        #expect(opened.contains { $0.contains("Firefox") } && opened.count == 1, "learned")
        try await say("Open my outwork email")
        try await say("Tell me about dolphins")
        #expect((session.reply ?? "").count < 220)
        // Taken back, it is as it was.
        if let entry = log.entries.first(where: { $0.request == "打开浏览器" }) { log.remember(entry.id, 0, false) }
        try await fresh()
        try await say("打开浏览器")
        #expect(!opened.isEmpty && !opened.contains { $0.contains("Firefox") }, "undone")
        print("LEARN pairs:\n" + log.entries.map { e in "   “\(e.request)” ← " + e.said.map { "“\($0.words)” [\($0.by ?? "")] → \(ReactionSettings.learned($0, log.lesson($0)))" }.joined(separator: " | ") }.joined(separator: "\n") + "\n   requests \(log.requests)")
    }
}
