import Foundation
import Testing
@testable import Aurafall

@Test func byeInAnyLanguage() {
    let jarvis = WakeName("Jarvis")
    for text in ["拜拜", "拜拜！", "再见。", "再見", "拜拜 Jarvis", "拜拜，贾维斯。", "拜拜加维斯", "好的，拜拜", "谢谢，再见！", "拜拜啦", "Bye Jarvis"] { #expect(jarvis.isGoodbye(text), "\(text)") }
    for text in ["跟小明说拜拜", "再见面的时候提醒我", "写一封再见的邮件", "拜托", "你好", "贾维斯", "Jarvis", "", "好的", "谢谢"] { #expect(!jarvis.isGoodbye(text), "\(text)") }
    #expect(WakeName("Nova").isGoodbye("拜拜 Nova") && !WakeName("Nova").isGoodbye("拜拜 Tom"))
}

@Test func theNameAloneIsEnoughOnceAGreetingWasHeard() {
    let jarvis = WakeName("Jarvis")
    for text in ["Say Jarvis.", "Niha Jarvis", "Hi Jarvis", "Jervis", "Hey, jar vis"] { #expect(jarvis.isIn(text), "\(text)") }
    for text in ["The jar is high", "Hi Travis", "High jars of jam", "", "Hi Charlie", "Okay."] { #expect(!jarvis.isIn(text), "\(text)") }
}

extension SharedAgentTests {
    /// "Hey Jarvis" said to a phone: the Mac listens again, and answers itself if it heard it too.
    @MainActor @Test func onlyOneAnswersToTheName() async throws {
        let scene = try await PhoneScene(), isCalledToo = scene.link.isCalledToo
        defer { scene.link.isCalledToo = isCalledToo; scene.end() }
        let phone = try scene.pair(), wav = Wave.encode([Float](repeating: 0.1, count: 16_000), rate: 16_000)
        func wake(_ words: String?, certain: Bool = false, who: VoiceCheck.Verdict = .off, macHeard: Bool = false) async throws -> String? {
            scene.link.words = { _, _ in (words, who) }
            scene.link.isCalledToo = { macHeard }
            return try await scene.ask("POST", "/v1/wake", phone.token, ["Content-Type": "audio/wav"].merging(certain ? ["X-Certain": "1"] : [:]) { $1 }, wav).json["status"] as? String
        }
        #expect(try await wake("Hey Jarvis") == "yes")
        #expect(try await wake("Say Jarvis.") == "yes", "a greeting is often misheard")
        #expect(try await wake("Hey Jarvis", macHeard: true) == "mac")
        #expect(try await wake("The jar is high") == "noName")
        #expect(try await wake(nil) == "noName")
        #expect(try await wake("Hey, Charles", certain: true) == "yes", "a phone that is certain is believed")
        #expect(try await wake("Bye Jarvis", certain: true) == "noName")
        #expect(try await wake("Hey Jarvis", who: .someoneElse, macHeard: true) == "notYou")
        #expect(try await wake("Hey Jarvis", who: .unsure) == "yes")
        // A phone that says it answers does so, whatever the Mac heard, and the Mac stays quiet.
        let before = scene.link.phoneAnswers
        defer { scene.link.phoneAnswers = before }
        var told = 0
        scene.link.phoneAnswers = { told += 1 }
        scene.link.isCalledToo = { Issue.record("nobody should wait for this"); return true }
        #expect(try await scene.ask("POST", "/v1/called", phone.token, ["X-Answers": "1"]).json["status"] as? String == "yes" && told == 1)
        // What it isn't sure of only counts if somebody calls it, not if they talk about it.
        for (words, who, status) in [("Hi Jarvis", VoiceCheck.Verdict.owner, "yes"), ("Jarvis is my app", .owner, "noName"), ("I told her about Jarvis", .owner, "noName"), ("Hey Jarvis", .someoneElse, "notYou")] {
            scene.link.words = { _, _ in (words, who) }
            #expect(try await scene.ask("POST", "/v1/wake", phone.token, ["Content-Type": "audio/wav", "X-Nearly": "1", "X-Answers": "1"], wav).json["status"] as? String == status, "\(words)")
        }
        #expect(told == 2)
        #expect(try await scene.ask("POST", "/v1/wake", nil, ["Content-Type": "audio/wav"], wav).status == 401)
        #expect(try await scene.ask("POST", "/v1/wake", phone.token, ["Content-Type": "audio/wav"], Data("no".utf8)).status == 415)
        #expect(scene.requests.isEmpty)
    }

    /// The Mac was quicker, and gives the conversation up.
    @MainActor @Test func aPhoneThatAnswersTakesOver() {
        let voice = Voice.shared, session = Session.shared, isLocked = Voice.isScreenLocked
        defer { Voice.isScreenLocked = isLocked; session.micOn = false; session.reply = nil }
        Voice.isScreenLocked = { false }
        session.reply = "It's 12 degrees."
        session.micOn = true
        voice.phoneAnswered()
        #expect(!session.micOn && session.reply == "It's 12 degrees.")
    }

    @MainActor @Test func theMacKnowsWhetherItHeardTheNameToo() async throws {
        let voice = Voice.shared, settings = AppSettings.shared, before = (settings.wakeByName, Voice.isScreenLocked, Away.isUserGone)
        defer { (settings.wakeByName, Voice.isScreenLocked, Away.isUserGone) = before; voice.heardItsName(at: .distantPast) }
        (settings.wakeByName, Voice.isScreenLocked, Away.isUserGone) = (true, { false }, { false })
        voice.heardItsName(at: .distantPast)
        let began = Date()
        #expect(await !voice.isCalledToo() && Date().timeIntervalSince(began) < 0.5, "a quiet room answers at once")
        voice.heardItsName(at: Date() - 1)
        #expect(await voice.isCalledToo())
        voice.heardItsName(at: Date() - 10)
        #expect(await !voice.isCalledToo())
        // Whoever has left the Mac, or locked it, only has the phone.
        voice.heardItsName()
        Voice.isScreenLocked = { true }
        #expect(await !voice.isCalledToo())
        (Voice.isScreenLocked, Away.isUserGone) = ({ false }, { true })
        #expect(await !voice.isCalledToo())
        (Away.isUserGone, settings.wakeByName) = ({ false }, false)
        #expect(await !voice.isCalledToo())
    }

    /// A request in the same breath as the name comes with it.
    @MainActor @Test func theNameIsNoPartOfTheRequest() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        let phone = try scene.pair(), wav = Wave.encode([Float](repeating: 0.1, count: 48_000), rate: 16_000)
        func say(_ all: String, afterName: String = "") async throws -> String? {
            scene.link.words = { samples, _ in (samples.count == 48_000 ? all : afterName, .off) }
            return try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString, "Content-Type": "audio/wav", "X-Language": "auto", "X-Name-Ends": "1000"], wav).json["heard"] as? String
        }
        #expect(try await say("Hey Jarvis, write a poem about rain") == "write a poem about rain")
        #expect(try await say("嘿假维斯写一首关于雨的诗", afterName: "写一首关于雨的诗") == "写一首关于雨的诗")
        scene.settings.wakeName = "Nova"
        defer { scene.settings.wakeName = WakeName.standard }
        #expect(try await say("Hey Jarvis, write a haiku") == "write a haiku", "phones only know one name")
    }

    /// Anybody near a locked phone can say "Hi Jarvis", but not yes, in however many words. A no is harmless.
    @MainActor @Test func aLockedPhoneCantSayYes() async throws {
        let judge = ConfirmAnswer.judge
        ConfirmAnswer.judge = { _, _ in .yes }
        defer { ConfirmAnswer.judge = judge }
        for (words, status, isDone) in [("yes", "locked", false), ("go ahead", "locked", false), ("no", "accepted", true),
                                        ("I think that looks good to me so let's send it to him now", "accepted", true)] {
            let scene = try await PhoneScene()
            defer { scene.end() }
            let phone = try scene.pair()
            scene.link.origin = phone.id
            let waiting = Task { await scene.session.confirm("Send this to Sam", seconds: 4) }
            while scene.session.confirmID == nil { try await Task.sleep(for: .milliseconds(5)) }
            scene.link.hear = { _ in words }
            let answer = try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString, "Content-Type": "audio/wav", "X-Locked": "1"], Wave.encode([0.1, 0.1], rate: 16_000))
            #expect(answer.json["status"] as? String == status, "\(words)")
            #expect((scene.session.confirmID == nil) == isDone, "\(words)")
            if !isDone { scene.session.resolveConfirm(false) }
            #expect(await waiting.value == false)
        }
    }
}

/// Whether the Mac agrees with the phone about the name, on recordings that the phone's model took for it. Lines: file, ms, wake or near, voice, words.
/// Opt-in: AURAFALL_NAMED=list.tsv swift test --filter e2eNameIsHeardAgain
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_NAMED"] != nil))
func e2eNameIsHeardAgain() async throws {
    #expect(await Dictation.shared.load())
    let list = try String(contentsOfFile: ProcessInfo.processInfo.environment["AURAFALL_NAMED"]!, encoding: .utf8)
    var right = [String: (Int, Int)]()
    for line in list.split(separator: "\n") {
        let p = line.split(separator: "\t").map(String.init), samples = try #require(Wave.decode(Data(contentsOf: URL(filePath: p[0]))))
        let end = min((Int(p[1])! + 150) * 16, samples.count), text = await Dictation.shared.transcribe(Array(samples[..<end])) ?? ""
        let isName = WakeName("Jarvis").isIn(text) && !WakeName("Jarvis").isGoodbye(text), group = p[2] + " " + p[4]
        right[group, default: (0, 0)].0 += isName ? 1 : 0
        right[group, default: (0, 0)].1 += 1
        if isName != (p[2] == "wake") { print("NAMED\t\(p[2])\t\(p[3])\t\(p[4])\t→\t\(text)") }
    }
    for (group, count) in right.sorted(by: { $0.key < $1.key }) { print("COUNT\t\(group)\t\(count.0)/\(count.1) taken for the name") }
}
