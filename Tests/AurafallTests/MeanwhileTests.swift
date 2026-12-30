import Foundation
import Testing
@testable import Aurafall

@MainActor @Test func onlyClearlyLongRequestsCountAsLong() {
    for text in ["Research the best laptops for students", "compare these two phones for me", "Write me a short essay about whales", "open Notes and then write a list and after that send it to me",
                 Array(repeating: "word", count: 30).joined(separator: " "), "帮我对比一下这两个手机", "写一篇关于鲸鱼的文章", "打开备忘录，然后写个清单，最后保存"] { #expect(Meanwhile.isLong(text), "\(text)") }
    for text in ["open Notes", "what time is it", "write milk in Notes", "summarize this page", "open Safari and then scroll down", "scroll down", "打开备忘录", "现在几点了"] { #expect(!Meanwhile.isLong(text), "\(text)") }
}

@MainActor @Test func aWishForSilenceIsHeard() {
    for text in ["don't respond", "Please don’t answer me now", "stop talking", "be quiet for a moment", "I'm talking to someone else", "I was not talking to you", "别说话", "不用回答", "我不是跟你说的"] { #expect(Meanwhile.asksForSilence(text), "\(text)") }
    for text in ["compare these two phones", "what is on my screen", "open Notes", "对比一下"] { #expect(!Meanwhile.asksForSilence(text), "\(text)") }
}

@MainActor @Test func thePhrasesTakeTurns() {
    let all = [Meanwhile.first, Meanwhile.firstChinese, Meanwhile.still, Meanwhile.stillChinese]
    for phrases in all {
        let said = (0..<200).map { _ in Meanwhile.shared.next(of: phrases) }
        #expect(zip(said, said.dropFirst()).allSatisfy { $0 != $1 } && Set(said) == Set(phrases))
    }
    // Should the microphone hear one, nothing stops, ends or goes ahead because of it.
    for text in all.joined() {
        #expect(!Voice.isStopCommand(text) && !Voice.onlyAsksForQuiet(text) && !Voice.isGoodbye(text) && !Voice.endsInGoodbye(text), "\(text)")
        #expect(!PhoneLink.isYes(text) && !PhoneLink.isNo(text) && !Teaching.isCorrection(text) && !Session.isComplaint(text), "\(text)")
    }
}

extension SharedAgentTests {
    @MainActor private final class Heard { var words: [String] = [] }

    /// A request under way with quick clocks and without Claude. `then` is what happens once it has begun.
    @MainActor private func said(_ text: String, for seconds: Double, then: (Session, Agent) -> Void = { _, _ in }) async -> [String] {
        let session = Session.shared, agent = Agent.shared, meanwhile = Meanwhile.shared, heard = Heard(), old = (Meanwhile.soon, Meanwhile.later, Meanwhile.muchLater, meanwhile.say)
        (Meanwhile.soon, Meanwhile.later, Meanwhile.muchLater) = (0.2, 1, 2)
        meanwhile.say = { words, _ in heard.words.append(words); return true }
        defer { (Meanwhile.soon, Meanwhile.later, Meanwhile.muchLater, meanwhile.say) = old; session.phase = .idle; session.reply = nil }
        agent.interrupt()
        PhoneLink.shared.origin = nil
        session.phase = .thinking
        meanwhile.begin(text)
        then(session, agent)
        try? await Task.sleep(for: .seconds(seconds))
        return heard.words
    }

    @MainActor @Test func aLongWaitIsFilled() async {
        Agent.shared.handle(["type": "assistant", "message": ["content": [["type": "text", "text": "Hello."]]]])   // it isn't being silent
        let long = "research whales", short = "open the door"
        func isFirst(_ said: [String]) -> Bool { said.count == 1 && Meanwhile.first.contains(said[0]) }
        #expect(isFirst(await said(long, for: 0.7)))
        #expect(await said(short, for: 0.7) == [])
        #expect(isFirst(await said(short, for: 1.5)))
        let both = await said(short, for: 2.6)
        #expect(both.count == 2 && isFirst(Array(both.prefix(1))) && Meanwhile.still.contains(both.last ?? ""))
        let chinese = await said("对比一下", for: 0.7)
        #expect(chinese.count == 1 && Meanwhile.firstChinese.contains(chinese.first ?? ""))

        // The reply came first, or a question, a takeover, a phone's request.
        #expect(await said(long, for: 0.7) { session, _ in session.phase = .idle } == [])
        #expect(await said(long, for: 0.7) { session, _ in session.phase = .confirming("Send it") } == [])
        #expect(await said(long, for: 0.7) { session, _ in session.phase = .asking("Which one?") } == [])
        #expect(await said(long, for: 0.7) { session, _ in session.phase = .paused } == [])
        #expect(await said(long, for: 0.7) { session, _ in session.phase = Agent.reconnecting } == [])
        #expect(await said(long, for: 0.7) { _, _ in PhoneLink.shared.origin = UUID() } == [])
        PhoneLink.shared.origin = nil
        #expect(await said("research whales, bye Jarvis", for: 0.7) == [])
        #expect(await said("compare them, but don't answer", for: 0.7) == [])
    }

    @MainActor @Test func nothingFillsTheWaitForAReplyBeingWritten() async {
        Agent.shared.handle(["type": "assistant", "message": ["content": [["type": "text", "text": "Hello."]]]])   // it isn't being silent
        func event(_ agent: Agent, _ e: [String: Any]) { agent.handle(["type": "stream_event", "event": e]) }
        func write(_ agent: Agent, _ text: String) {
            event(agent, ["type": "message_start"])
            event(agent, ["type": "content_block_delta", "delta": ["type": "text_delta", "text": text]])
        }
        #expect(await said("research whales", for: 0.7) { write($1, "Whales are") } == [])
        // Those words were only about what it does next.
        #expect(await said("research whales", for: 0.7) {
            write($1, "Let me look")
            event($1, ["type": "content_block_start", "content_block": ["type": "tool_use", "id": "1", "name": "mcp__aurafall__screenshot"]])
        }.count == 1)
        // Told to be silent, it stays silent until Claude speaks again.
        func reply(_ text: String) { Agent.shared.handle(["type": "assistant", "message": ["content": [["type": "text", "text": text]]]]) }
        reply("…")
        #expect(await said("research whales", for: 0.7) == [])
        reply("Hello.")
        #expect(await said("research whales", for: 0.7).count == 1)
    }

    /// An emoji alone has nothing to read, and as long as it counts as being read nobody is listened to.
    @MainActor @Test func anEmojiKeepsNobodyWaiting() async {
        let speaker = Speaker.shared, settings = AppSettings.shared, old = (settings.speakReplies, settings.voiceID, Speaker.volume)
        (settings.speakReplies, settings.voiceID, Speaker.volume) = (true, "com.apple.voice.compact.en-US.Samantha", 0)   // one of the Mac's own
        PhoneLink.shared.origin = nil
        defer { speaker.stop(); (settings.speakReplies, settings.voiceID, Speaker.volume) = old }
        speaker.stop()
        speaker.say("👍")
        #expect(speaker.isSpeaking)
        #expect(await AppControl.waitUntil(2) { !speaker.isSpeaking })
    }

    /// With the real voice: the reply follows the phrase and neither cuts the other off.
    @MainActor @Test func theReplyWaitsForThePhrase() async {
        let speaker = Speaker.shared, settings = AppSettings.shared, old = (settings.speakReplies, Speaker.volume)
        settings.speakReplies = true
        Speaker.volume = 0
        PhoneLink.shared.origin = nil
        defer { speaker.stop(); (settings.speakReplies, Speaker.volume) = old }
        speaker.stop()
        #expect(speaker.fillIn("Okay, let me see.", in: .en) && speaker.isFillingIn)
        #expect(!speaker.fillIn("Okay, let me see.", in: .en))
        speaker.say("The capital is Canberra.")
        #expect(speaker.isFillingIn)   // not cut off
        #expect(await AppControl.waitUntil(8) { speaker.isSpeaking && !speaker.isFillingIn })
        #expect(await AppControl.waitUntil(8) { !speaker.isSpeaking })

        // A sentence that turned out to be no reply goes, the phrase stays.
        #expect(speaker.fillIn("Okay, let me see.", in: .en))
        let script = speaker.begin("The page is open.")
        #expect(script != nil && speaker.isReading(script!))
        script?.end()
        speaker.stop(script!)
        #expect(speaker.isFillingIn && !speaker.isReading(script!))
        #expect(await AppControl.waitUntil(8) { !speaker.isSpeaking })
        // The next one still gets its turn, and "stop" ends both.
        #expect(speaker.fillIn("Okay, let me see.", in: .en))
        speaker.say("The capital is Canberra.")
        speaker.stop()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!speaker.isSpeaking)
    }

    /// Whoever talked into a phone hears it there, apart from the reply. Not whoever typed, nor on an app that would take it for the reply.
    @MainActor @Test func aPhoneHearsThatItIsAtIt() async throws {
        let scene = try await PhoneScene(), link = scene.link, session = scene.session, old = (Meanwhile.soon, Meanwhile.later), quiet = QuietHours.isNow
        (Meanwhile.soon, Meanwhile.later) = (0.2, 0.2)
        defer { (Meanwhile.soon, Meanwhile.later) = old; QuietHours.isNow = quiet; scene.end() }
        let phone = try scene.pair(), events = try scene.client(), wav = Wave.encode([0.1, 0.1], rate: 16_000)
        events.send(scene.bytes("GET", "/v1/events", phone.token))
        _ = await events.read(for: 2) { String(decoding: $0, as: UTF8.self).contains("\"phase\"") }
        link.hear = { _ in "make a haiku" }
        Agent.shared.handle(["type": "assistant", "message": ["content": [["type": "text", "text": "Hello."]]]])   // it isn't being silent
        func aside() -> [String: Any]? { link.state(for: phone.id)["aside"] as? [String: Any] }
        func ask(_ headers: [String: String], _ body: Data) async throws -> [String: Any]? {
            session.stop()
            #expect(try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString].merging(headers) { $1 }, body).json["status"] as? String == "accepted")
            #expect(aside() == nil)   // not the one before
            _ = await AppControl.waitUntil(0.8) { aside() != nil }
            return aside()
        }
        let spoken = ["Content-Type": "audio/wav", "X-Knows": "aside, countdown", "X-Called": "1"], said = try await ask(spoken, wav), state = link.state(for: phone.id)
        #expect(Meanwhile.first.contains(said?["text"] as? String ?? "") && said?["id"] is String && said?["lang"] as? String == "en")
        #expect(state["reply"] is NSNull && state["phase"] as? String == "thinking")
        scene.claudeReplies("Here it is.")
        #expect(aside() == nil && link.state(for: phone.id)["reply"] as? String == "Here it is.")
        #expect(try await ask(["Content-Type": "audio/wav"], wav) == nil)
        #expect(try await ask(["Content-Type": "audio/wav", "X-Knows": "aside, countdown"], wav) == nil)   // later in a conversation, it may only have overheard that
        #expect(try await ask(["X-Knows": "aside, countdown"], try JSONSerialization.data(withJSONObject: ["text": "make a haiku"])) == nil)
        QuietHours.isNow = { true }
        #expect(try await ask(spoken, wav) == nil)
    }
}
