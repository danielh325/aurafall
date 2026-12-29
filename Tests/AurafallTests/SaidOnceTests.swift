import AVFoundation
import Foundation
import Testing
@testable import Aurafall

private let day = Date()
/// Said from one second to another.
private func said(_ from: Double, _ to: Double) -> ClosedRange<Date> { day.addingTimeInterval(from)...day.addingTimeInterval(to) }

@MainActor @Test func theSecondCopyIsRecognisedInAnyOrder() {
    let one = UUID(), other = UUID()
    for (first, second) in [(SaidOnce.Ear.mac, SaidOnce.Ear.phone(one)), (.phone(one), .mac), (.phone(one), .phone(other))] {
        let once = SaidOnce()
        #expect(once.hears("Open Notes.", by: first, during: said(0, 1)) == .new)
        once.did("Open Notes.", by: first, during: said(0, 1))
        #expect(once.hears("open notes", by: second, during: said(0.2, 1.4)) == .copy(of: first, isLatest: true))
    }
}

@MainActor @Test func whoeverRepeatsThemselvesWantsItTwice() {
    let phone = SaidOnce.Ear.phone(UUID())
    // Heard by one device only.
    let alone = SaidOnce()
    for time in 0..<3 {
        #expect(alone.hears("next slide", by: .mac, during: said(Double(time) * 2, Double(time) * 2 + 0.8)) == .new)
        alone.did("next slide", by: .mac, during: said(Double(time) * 2, Double(time) * 2 + 0.8))
    }
    // Heard by both, in every order in which the four can come: it is done twice.
    let copies: [(SaidOnce.Ear, ClosedRange<Date>)] = [(.mac, said(0, 0.8)), (.mac, said(2, 2.8)), (phone, said(0.4, 1.6)), (phone, said(2.4, 3.6))]
    for order in [[0, 2, 1, 3], [0, 1, 2, 3], [2, 0, 3, 1], [2, 3, 0, 1], [0, 2, 3, 1], [2, 0, 1, 3]] {
        let once = SaidOnce()
        var times = 0
        for i in order where once.hears("next slide", by: copies[i].0, during: copies[i].1) == .new {
            times += 1
            once.did("next slide", by: copies[i].0, during: copies[i].1)
        }
        #expect(times == 2, "\(order)")
    }
}

@MainActor @Test func onlyWhatWasSaidAtTheSameTimeIsACopy() {
    let phone = SaidOnce.Ear.phone(UUID()), once = SaidOnce()
    once.did("open notes", by: .mac, during: said(0, 1))
    #expect(once.hears("open notes", by: phone, during: said(5, 6)) == .new)
    #expect(once.hears("what's the weather tomorrow", by: phone, during: said(0, 1)) == .new, "somebody else, near the phone")
    #expect(once.hears("open notes", by: phone, during: said(1.8, 2.9)) == .copy(of: .mac, isLatest: true), "a slow connection")
    // The latest request is another one by now.
    let busy = SaidOnce()
    busy.did("open notes", by: .mac, during: said(0, 1))
    busy.did("write a letter to my landlord", by: .mac, during: said(1.5, 3))
    #expect(busy.hears("open notes", by: phone, during: said(0.3, 1.3)) == .copy(of: .mac, isLatest: false))
}

@MainActor @Test func mostlyTheSameWordsAreEnough() {
    for (a, b) in [("set a timer for 15 minutes", "set a timer for 50 minutes"), ("open notes", "opennodes"), ("Reply to Sam.", "reply to Sam"), ("打开浏览器", "打开游览器"), ("yes", "Yes."),
                   ("scroll down please", "scroll down")] {
        #expect(SaidOnce.isPart(a, of: b) && SaidOnce.isPart(b, of: a), "\(a) / \(b)")
    }
    for (a, b) in [("open notes", "what's the weather"), ("yes", "no"), ("打开浏览器", "明天天气怎么样"), ("", "open notes"), ("tell me about the meeting tomorrow", "I went to the supermarket yesterday")] {
        #expect(!SaidOnce.isPart(a, of: b) && !SaidOnce.isPart(b, of: a), "\(a) / \(b)")
    }
}

/// A phone ends a sentence after a shorter pause than the Mac, so one may get in two parts what the other gets whole.
@MainActor @Test func partsOfASentenceAreNotDoneAgain() {
    let phone = SaidOnce.Ear.phone(UUID())
    func parts() -> SaidOnce {
        let once = SaidOnce()
        once.did("open notes", by: phone, during: said(0.3, 1.3))
        return once
    }
    // Both parts are done, then the whole comes.
    let both = parts()
    both.did("and write a short poem about rain", by: phone, during: said(2.4, 5.3))
    #expect(both.hears("open notes and write a short poem about rain", by: .mac, during: said(0, 5)) == .copy(of: phone, isLatest: true))
    // Only the first part is: the rest must not be lost, and what comes of it later isn't done again.
    let first = parts(), whole = "open notes and write a short poem about rain"
    #expect(first.hears(whole, by: .mac, during: said(0, 5)) == .more(than: "open notes"))
    first.did(whole, by: .mac, during: said(0, 5))
    #expect(first.hears("and write a short poem about rain", by: phone, during: said(2.4, 5.3)) == .copy(of: .mac, isLatest: true))
    // The whole is done, then both parts come.
    let last = SaidOnce()
    last.did(whole, by: .mac, during: said(0, 5))
    #expect(last.hears("open notes", by: phone, during: said(0.3, 1.3)) == .copy(of: .mac, isLatest: true))
    #expect(last.hears("and write a short poem about rain", by: phone, during: said(2.4, 5.3)) == .copy(of: .mac, isLatest: true))
}

extension SharedAgentTests {
    @MainActor @Test func aPhoneNextToTheMacDoesNothingTwice() async throws {
        let scene = try await PhoneScene(), link = scene.link, session = scene.session, once = SaidOnce.shared
        defer { once.forget(); scene.end() }
        let phone = try scene.pair(), wav = Wave.encode([Float](repeating: 0.1, count: 16_000), rate: 16_000)
        /// One second of speech that ended `ago` seconds ago.
        func say(_ words: String, ago: Double?, byItself: Bool = true, more: [String: String] = [:]) async throws -> String? {
            link.words = { _, _ in (words, .off) }
            var headers = ["X-Request-ID": UUID().uuidString, "Content-Type": "audio/wav"].merging(more) { $1 }
            if let ago { headers["X-Spoken-Ago"] = "\(Int(ago * 1000))" }
            if byItself { headers["X-By-Itself"] = "1" }
            return try await scene.ask("POST", "/v1/say", phone.token, headers, wav).json["status"] as? String
        }
        func fresh() { scene.agent.interrupt(); session.stop(); once.forget(); link.origin = nil; (session.phase, session.reply, session.transcript) = (.idle, nil, []) }
        func atMac(_ words: String) {
            let now = Date()
            once.did(words, by: .mac, during: now.addingTimeInterval(-1)...now)
            session.submit(words)
        }
        func moved() -> Int? { link.state(for: phone.id)["macListens"] as? Int }

        // The Mac was quicker.
        fresh()
        atMac("make a haiku")
        #expect(try await say("Make a haiku.", ago: 0.3) == "mac")
        #expect(scene.requests == ["You: make a haiku"] && link.origin == nil)
        // The phone doesn't know when it was said: an older app, as before.
        #expect(try await say("Make a haiku.", ago: nil) == "accepted")

        // Too far from the Mac, everything is done.
        fresh()
        #expect(try await say("make a haiku", ago: 0.3) == "accepted")
        #expect(try await say("make a haiku", ago: 0) == "accepted")
        #expect(scene.requests.count == 2 && link.origin == phone.id && moved() == nil)

        // The phone was quicker: the Mac's copy is dropped, and the Mac takes over, with the answer.
        fresh()
        #expect(try await say("make a haiku", ago: 0.3) == "accepted")
        let now = Date()
        guard case .copy(let ear, _) = once.hears("make a haiku", by: .mac, during: now.addingTimeInterval(-1.3)...now) else { Issue.record("not recognised"); return }
        link.isHeardHere(ear)
        #expect(link.origin == nil && moved() != nil && scene.requests.count == 1)
        let before = moved()!
        link.isHeardHere(ear)
        #expect(moved()! > before)

        // While the phone is asked for a yes, the question stays there.
        fresh()
        #expect(try await say("make a haiku", ago: 0.3) == "accepted")
        let answer = Task { await session.confirm("Send it", seconds: 5) }
        while session.confirmID == nil { try await Task.sleep(for: .milliseconds(10)) }
        link.isHeardHere(.phone(phone.id))
        #expect(link.origin == phone.id)
        // Begun before the question was there, a "yes" was the answer to something else.
        #expect(try await say("yes", ago: 0.1) == "nothing")
        #expect(session.confirmID != nil)
        try await Task.sleep(for: .seconds(1.2))
        // One "yes" answers one question.
        #expect(try await say("yes", ago: 0.1) == "accepted")
        #expect(await answer.value)
        // The same for typed words.
        func type(_ words: String, ago: Double, isLocked: Bool = false) async throws -> String? {
            var headers = ["X-Request-ID": UUID().uuidString, "Content-Type": "application/json", "X-Spoken-Ago": "\(Int(ago * 1000))"]
            if isLocked { headers["X-Locked"] = "1" }
            return try await scene.ask("POST", "/v1/say", phone.token, headers, Data(#"{"text":"\#(words)"}"#.utf8)).json["status"] as? String
        }
        let typed = Task { await session.confirm("Send it as well", seconds: 5) }
        while session.confirmID == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try await type("yes", ago: 5) == "nothing")
        #expect(session.confirmID != nil)
        #expect(try await type("yes", ago: 0) == "accepted")
        #expect(await typed.value)
        // And for "Yes, delete it", which only a question about deleting takes for a plain yes.
        let risky = Task { await session.confirm("Delete the folder", kinds: [.deleting], seconds: 5) }
        while session.confirmID == nil { try await Task.sleep(for: .milliseconds(10)) }
        for late in ["Yes, delete it", "Yes, pay it now"] { #expect(try await type(late, ago: 5) == "nothing", "\(late)") }
        #expect(try await type("Yes yes, go ahead, delete it now please", ago: 0, isLocked: true) == "locked")
        #expect(session.confirmID != nil)
        #expect(try await type("Yes, delete it", ago: 0) == "accepted")
        #expect(await risky.value)
        PhoneLink.confirmSeconds = 0.6
        let next = Task { await session.confirm("Delete it", seconds: 0.6) }
        while session.confirmID == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(once.hears("Yes.", by: .mac, during: Date().addingTimeInterval(-0.8)...Date()) != .new)
        #expect(await !next.value)

        // The talk button: not done again, but the phone gets the answer.
        fresh()
        atMac("make a haiku")
        #expect(try await say("make a haiku", ago: 0.3, byItself: false) == "accepted")
        #expect(scene.requests.count == 1 && link.origin == phone.id)
        scene.claudeReplies("Rain on the window.")
        #expect(link.state(for: phone.id)["reply"] as? String == "Rain on the window.")
        // Also if the Mac has it already. And whoever holds the button isn't sent away.
        fresh()
        atMac("make a haiku")
        scene.claudeReplies("Rain on the window.")
        #expect(try await say("make a haiku", ago: 0.3, byItself: false) == "accepted")
        #expect(link.state(for: phone.id)["reply"] as? String == "Rain on the window.")
        let last = moved()
        link.isHeardHere(.phone(phone.id))
        #expect(moved() == last && link.origin == phone.id)

        // "Stop" always counts, and a "bye" is only answered once.
        fresh()
        atMac("stop")
        #expect(try await say("stop", ago: 0.2) == "stopped")
        once.did("Bye Jarvis", by: .mac, during: Date().addingTimeInterval(-1)...Date())
        #expect(try await say("bye Jarvis", ago: 0.2) == "mac")
        // The part the Mac missed is still done.
        fresh()
        atMac("make a haiku")
        #expect(try await say("make a haiku and read it to me slowly", ago: 0.2) == "accepted")
        #expect(scene.requests.count == 2)
    }

    /// The same speech at the Mac's microphone and from a phone, with real recognition at both.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1")) func e2eBothHearIt() async throws {
        let scene = try await PhoneScene(), link = scene.link, session = scene.session, voice = Voice.shared, settings = scene.settings, once = SaidOnce.shared, mac = PretendMac()
        Tools.standIn = { await mac.run($0, $1) }
        (settings.wakeByName, settings.wakeName) = (true, "Jarvis")
        link.hear = { await Dictation.shared.transcribe($0) }
        #expect(await Dictation.shared.load())
        defer {
            settings.wakeByName = false
            voice.stop(); scene.agent.interrupt(); session.stop()
            Tools.standIn = nil
            once.forget(); scene.end()
        }
        let phone = try scene.pair(), format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512
        var phoneWasFirst = 0
        for (words, delay, isNear) in [("tell me about the meeting tomorrow", 0.05, true), ("tell me about the meeting tomorrow", -0.9, true), ("write a short note about the garden", 0.05, true),
                                       ("write a short note about the garden", -0.9, true), ("scroll down", 1.5, true), ("scroll down", -0.9, true), ("tell me about the meeting tomorrow", 0.05, false)] {
            scene.agent.interrupt(); session.stop(); scene.agent.interrupt(); once.forget()
            link.origin = nil
            (session.phase, session.transcript, session.input, session.reply) = (.idle, [], "", nil)
            #expect(await voice.prepare())
            session.micOn = true
            let speech = try audio([(words, silence: 0)], by: "Samantha").samples, sound = [Float](repeating: 0, count: 12_000) + speech + [Float](repeating: 0, count: 24_000 * 4), began = Date()
            // The phone has it after a pause of 0.9 s, and then it takes `delay` to get here. Below zero it is quicker than the Mac.
            let recording = Wave.encode(stride(from: 0, to: speech.count - 1, by: 3).flatMap { [speech[$0], (speech[$0 + 1] + speech[min($0 + 2, speech.count - 1)]) / 2] } + [Float](repeating: 0, count: 14_400), rate: 16_000)
            let sending = Task { () -> String? in
                try await Task.sleep(for: .seconds(0.5 + Double(speech.count) / 24_000 + 0.9 + delay))
                return try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString, "Content-Type": "audio/wav", "X-By-Itself": "1", "X-Spoken-Ago": "0"], recording).json["status"] as? String
            }
            let done = mac.log.count, movedBefore = link.state(for: phone.id)["macListens"] as? Int
            for n in 0..<sound.count / frames {
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
                buffer.frameLength = AVAudioFrameCount(frames)
                for i in 0..<frames { buffer.floatChannelData![0][i] = (isNear ? sound[n * frames + i] : 0) + Float.random(in: -0.001...0.001) }
                voice.tap.ingest(buffer)
                try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 24_000 - Date().timeIntervalSince(began))))
            }
            let status = try await sending.value, moved = link.state(for: phone.id)["macListens"] as? Int != movedBefore
            print("BOTH \(words) | phone after \(delay) s, near \(isNear) | \(scene.requests) | done \(mac.log.count - done) | phone told \(status ?? "-"), sent back \(moved) | bar “\(session.input)”")
            #expect(scene.requests.count == 1, "\(words), \(delay)")
            if isNear { #expect(status == (moved ? "accepted" : "mac")) }   // whichever was first, it goes on at the Mac
            if moved { phoneWasFirst += 1 }
            if !isNear { #expect(status == "accepted" && !moved && link.origin == phone.id) }
            #expect(session.input.isEmpty)
        }
        #expect(phoneWasFirst > 0)
    }
}
