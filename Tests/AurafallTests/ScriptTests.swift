import Foundation
import Testing
@testable import Aurafall

/// What is handed on when the text arrives letter by letter, and the rest at its end.
private func pieces(_ text: String) -> [String] {
    var reader = SentenceReader(), out: [String] = []
    for end in text.indices.dropFirst() { if let next = reader.next(in: String(text[..<end])) { out.append(next) } }
    if let next = reader.next(in: text) { out.append(next) }
    let rest = reader.rest(of: text)
    return out + (rest.isEmpty ? [] : [rest])
}

@Test func sentencesAreTakenOffAsTheyAreWritten() {
    #expect(pieces("It is 3.5 meters. That is long! Isn't it? Yes") == ["It is 3.5 meters.", "That is long!", "Isn't it?", "Yes"])
    #expect(pieces("Use a browser, e.g. Safari, i.e. Apple's own. Ask Dr. Smith or J. Doe at 5 p.m. today.") == ["Use a browser, e.g. Safari, i.e. Apple's own.", "Ask Dr. Smith or J. Doe at 5 p.m. today."])
    #expect(pieces("黑洞很重。光也逃不掉！为什么？因为引力。") == ["黑洞很重。", "光也逃不掉！", "为什么？", "因为引力。"])
    #expect(pieces("She said “go.” Then she left... Nobody knows why?! Me neither.") == ["She said “go.”", "Then she left...", "Nobody knows why?!", "Me neither."])
    #expect(pieces("1. Open Notes.\n2. Press command N.\nDone") == ["1. Open Notes.", "2. Press command N.", "Done"])
    #expect(pieces("Open main.swift or v2.0.1 on example.com today") == ["Open main.swift or v2.0.1 on example.com today"])
    #expect(pieces("**Done.** All tests pass.") == ["**Done.**", "All tests pass."])
    #expect(pieces("One sentence.") == ["One sentence."] && pieces("") == [])
    var reader = SentenceReader()
    #expect(reader.next(in: "It costs 3.") == nil && reader.next(in: "It costs 3. ") == nil && reader.next(in: "It costs 3.5") == nil)
    #expect(reader.next(in: "One. Two. Three. Fo") == "One. Two. Three." && reader.rest(of: "One. Two. Three. Four") == "Four")   // all at once
}

@Test func whatClaudeIsAboutToDoIsNoReply() {
    for text in ["Let me check the screen.", "I'll open Safari.", "Okay, let me look.", "Sure. I'll do that.", "I’m going to open it.", "Checking the tests now.", "It failed. Let me fix it.", "让我看看屏幕。", "好的，我来打开。", "我先看一下。"] {
        #expect(SentenceReader.isAnnouncement(text), "\(text)")
    }
    for text in ["A heat pump moves heat.", "The capital is Canberra.", "Press command N.", "You can let me know.", "黑洞是引力极强的区域。", "Illness can last a week."] { #expect(!SentenceReader.isAnnouncement(text), "\(text)") }
}

@Test func soundFitsThroughASlowRelay() async throws {
    let voice = try spoken("The last build passed without any errors.", by: "Samantha"), plain = Wave.bytes(voice)
    var step = 0, small = Data(), back = Data()
    for start in stride(from: 0, to: plain.count, by: 6000) {
        let piece = Wave.pack(plain[start..<min(plain.count, start + 6000)], step: &step)
        small += piece
        back += Wave.unpack(piece)   // each by itself
    }
    #expect(back.count == plain.count && small.count < plain.count / 4 + 5 * (plain.count / 6000 + 1))
    func numbers(_ d: Data) -> [Double] { stride(from: 0, to: d.count, by: 2).map { Double(Int16(truncatingIfNeeded: Int(d[$0]) | Int(d[$0 + 1]) << 8)) } }
    let was = numbers(plain), noise = zip(was, numbers(back)).map { $0 - $1 }.reduce(0) { $0 + $1 * $1 }
    #expect(10 * log10(was.reduce(0) { $0 + $1 * $1 } / noise) > 20)
    for count in 0..<5 { var step = 0; let few = Wave.bytes([Float](repeating: 0.3, count: count)); #expect(Wave.unpack(Wave.pack(few, step: &step)).count == few.count) }
    #expect(Wave.unpack(Data([1, 2])) == Data() && Wave.unpack(Data([0, 0, 200, 0, 1])) == Data())

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), wav = folder.appendingPathComponent("a.wav"), aac = folder.appendingPathComponent("a.aac")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Wave.encode(voice, rate: 16_000).write(to: wav)
    let convert = try Process.run(URL(filePath: "/usr/bin/afconvert"), arguments: ["-f", "adts", "-d", "aac", "-b", "32000", wav.path, aac.path])
    convert.waitUntilExit()
    let sent = try Data(contentsOf: aac), heard = try #require(await Wave.decodeAAC(sent))
    #expect(sent.count < plain.count / 5 && abs(heard.count - voice.count) < 6000)
    for broken in [Data(), Data([0xFF, 0xF1]), Data([0xFF, 0xF1] + [UInt8](repeating: 7, count: 500)), Data("RIFF....".utf8)] { #expect(await Wave.decodeAAC(broken)?.isEmpty != false) }
}

@Test func aReplyBeginsWithoutSilence() {
    let quiet = [Float](repeating: 0.001, count: 9000), voice: [Float] = [0.5, -0.5, 0, 0.2]
    #expect(NaturalVoice.withoutLead(quiet + voice + quiet) == quiet.prefix(800) + voice + quiet)
    #expect(NaturalVoice.withoutLead(voice) == voice && NaturalVoice.withoutLead([]) == [] && NaturalVoice.withoutLead(quiet) == quiet)
}

@Test func itTalksFasterOrSlowerInTheSameVoice() throws {
    let rate = 24_000, tone = (0..<2 * rate).map { Float(sin(2 * .pi * 220 * Double($0) / Double(rate))) * 0.5 }
    for speed in [0.5, 0.8, 1, 1.5, 2] {
        let out = try Tempo.change(tone, by: speed, rate: rate), middle = out[out.count / 4..<out.count * 3 / 4]
        #expect(abs(Double(out.count) * speed / Double(tone.count) - 1) < 0.01, "\(speed)")
        let ups = zip(middle, middle.dropFirst()).count { $0 < 0 && $1 >= 0 }
        #expect(abs(Double(ups) / (Double(middle.count) / Double(rate)) - 220) < 5, "\(speed): \(ups)")   // as high as before
    }
    #expect(try Tempo.change([], by: 2, rate: rate) == [] && Tempo.change(tone, by: 1, rate: rate) == tone)
    #expect(Tempo.rate(1) == 0.5 && Tempo.rate(1, for: "com.apple.eloquence.zh-CN.Eddy") == 0.5 && Tempo.rate(0.5) == 0 && Tempo.rate(9) == 0.7)
    #expect(Tempo.rate(1.5) < Tempo.rate(2) && Tempo.rate(0.7) < Tempo.rate(0.9) && Tempo.label(1) == "1×" && Tempo.label(1.5) == "1.5×")
}

@MainActor @Test func aScriptGrowsAndEndsWithASentence() async {
    let script = Script()
    script.add("One.")
    #expect(await script.part(0) == "One.")
    let second = Task { await script.part(1) }, third = Task { await script.part(2) }
    try? await Task.sleep(for: .milliseconds(20))
    script.add("Two.")
    #expect(await second.value == "Two.")
    script.end()
    #expect(await third.value == nil)
    script.add("Too late.")
    #expect(script.text == "One. Two.")
    let short = Script(limit: 20)
    short.add("Twelve chars")
    short.add("One. Two and three and four.")
    #expect(short.text == "Twelve chars One." && short.isWhole)
    #expect(Script("No end in sight", limit: 6).text == "No end")
    // Nobody can read out an emoji by itself, and trying would make another voice begin all over again.
    let party = Script()
    ["Done.", "🎉", "…", "All 3 tests passed 🎉."].forEach(party.add)
    #expect(party.text == "Done. All 3 tests passed 🎉.")
}

/// The output can change while the rest of a reply is still being made, and then nobody should hear it all again.
@MainActor @Test func whatWasHeardIsCountedFromTheStart() async {
    let (events, signal) = AsyncStream<Void>.makeStream(), heard = NaturalVoice.Heard()
    var isRunning = true
    let counting = Task { await heard.follow(events) { isRunning } }
    signal.yield()
    signal.yield()
    #expect(await AppControl.waitUntil(2) { heard.count == 2 })
    isRunning = false   // the output has changed, and now all that is left is reported as played
    signal.yield()
    await counting.value
    #expect(heard.count == 2)

    let (others, end) = AsyncStream<Void>.makeStream(), all = NaturalVoice.Heard()
    all.total = 1
    let whole = Task { await all.follow(others) { true } }
    end.yield()
    await whole.value
    #expect(all.count == 1)
}

extension SharedAgentTests {
    /// What a phone hears of a reply while Claude writes it.
    @MainActor @Test func aReplyIsReadFromItsFirstSentenceOn() async throws {
        let scene = try await PhoneScene(voice: true), agent = scene.agent
        defer { scene.end() }
        var said: [String] = []
        scene.link.voice = { { text, part in said.append(text); part([0.1]) } }
        let phone = try scene.pair(platform: "android"), old = try scene.pair("Old")
        func event(_ e: [String: Any]) { agent.handle(["type": "stream_event", "event": e]) }
        func write(_ text: String) { for c in text { event(["type": "content_block_delta", "delta": ["type": "text_delta", "text": String(c)]]) } }
        func begin() { event(["type": "message_start"]); event(["type": "content_block_start", "content_block": ["type": "text"]]) }
        func end(_ text: String, error: Bool = false) {
            if !text.isEmpty { agent.handle(["type": "assistant", "message": ["content": [["type": "text", "text": text]]]]) }
            agent.handle(error ? ["type": "result", "is_error": true, "result": "It broke."] : ["type": "result"])
        }
        func use(_ tool: String) {
            event(["type": "content_block_start", "content_block": ["type": "tool_use", "id": UUID().uuidString, "name": "mcp__aurafall__\(tool)"]])
            agent.handle(["type": "assistant", "message": ["content": [["type": "tool_use", "id": UUID().uuidString, "name": "mcp__aurafall__\(tool)", "input": [:]]]]])
        }
        func ask(_ token: String, plays: Bool = true) async throws {
            said = []
            #expect(try await scene.ask("POST", "/v1/say", token, ["X-Request-ID": UUID().uuidString, "X-Parts": plays ? "1" : ""], Data(#"{"text":"make a haiku"}"#.utf8)).status == 200)
        }
        func settled(_ expected: [String]) async -> Bool { await AppControl.waitUntil(2) { said == expected } }
        func shown(_ id: UUID) -> (reply: String?, speech: String?, phase: String?) { let s = scene.link.state(for: id); return (s["reply"] as? String, s["speech"] as? String, s["phase"] as? String) }

        try await ask(phone.token)
        begin(); write("It is 3.5 meters. That")
        #expect(await settled(["It is 3.5 meters."]))
        let first = shown(phone.id)
        #expect(first.reply == "It is 3.5 meters." && first.speech != nil && first.phase == "thinking")
        write(" is long. Really.")
        end("It is 3.5 meters. That is long. Really.")
        #expect(await settled(["It is 3.5 meters.", "That is long.", "Really."]))
        #expect(shown(phone.id) == ("It is 3.5 meters. That is long. Really.", first.speech, "idle"))   // one recording for all of it
        #expect(try await scene.ask("GET", "/v1/speech/\(first.speech!)", phone.token).body.count == 44 + 2 * 3)

        // An app that doesn't play it in parts gets all of it at the end, as before.
        try await ask(old.token, plays: false)
        begin(); write("One. Two. Three")
        #expect(shown(old.id).speech == nil && said.isEmpty)
        end("One. Two. Three")
        #expect(await settled(["One. Two. Three"]))

        // What Claude writes before it acts isn't said, and neither is what comes between actions.
        try await ask(phone.token)
        begin(); write("Let me look at that. The page is open. "); use("screenshot")
        begin(); write("The test failed. The cart is wrong. "); use("screenshot")
        #expect(said.isEmpty && shown(phone.id).speech == nil)
        begin(); write("It works. All is well."); end("It works. All is well.")
        #expect(await settled(["It works. All is well."]))

        // If it acts after a sentence that looked like a reply, the rest of that is dropped.
        try await ask(phone.token)
        begin(); write("The page is open. It shows"); use("screenshot")
        begin(); write("Done. Bye."); end("Done. Bye.")
        #expect(await settled(["The page is open.", "Done. Bye."]))

        // The hidden "ok" after a reply that came with the steps.
        try await ask(phone.token)
        begin(); use("do_steps")
        #expect(agent.tell("I opened it.").contains("just been told"))
        begin(); write("ok"); end("ok")
        #expect(await settled(["I opened it."]))

        // A failure in the middle is told; a stop ends it all.
        try await ask(phone.token)
        begin(); write("One. Two"); end("", error: true)
        #expect(await settled(["One.", "It broke."]))
        try await ask(phone.token)
        begin(); write("One. Two")
        #expect(await settled(["One."]))
        scene.session.stop()
        try await Task.sleep(for: .milliseconds(100))
        #expect(said == ["One."])

        // If the connection to Claude breaks off, that was all of it, and nobody waits for more.
        try await ask(phone.token)
        begin(); write("One. Two")
        #expect(await settled(["One."]))
        let cut = try #require(shown(phone.id).speech)
        agent.handle(["type": "result", "is_error": true, "api_error": "no_response", "result": "API Error: No response"])
        #expect(try await scene.ask("GET", "/v1/speech/\(cut)", phone.token).body.count == 44 + 2)
    }
}
