import AVFoundation
import Testing
@testable import Aurafall

@Test func bothRecognizersDecideWhetherItWasMandarin() {
    func pick(_ text: String, _ confidence: Double, _ english: String?) -> String? { LanguageGuess.mandarin(Heard(text: text, confidence: confidence), unlike: english) }
    #expect(pick("吃葡萄不吐葡萄皮", 0.86, "She's a pothol, but a pothol pig.") == "吃葡萄不吐葡萄皮")   // real recordings, all of them
    #expect(pick("深圳啊或者是上海", 0.6, "深圳啊,或者是上海") != nil)   // both wrote Chinese
    #expect(pick("OK，所以我 comefrom福建。", 0.83, "Okay, so you, what comes from福建?") != nil)
    #expect(pick("不给 resoral。", 0.7, "Book your restaurant.") == nil)
    #expect(pick("嗯 ， In't like hotport。", 0.78, "MM I like hot pot.") == nil)
    #expect(pick("Stop", 0.94, "Stop.") == nil && pick("", 0, nil) == nil)
    #expect(pick("是", 0.99, "Okay.") == nil && pick("好。", 0.99, nil) == nil)   // what a noise is heard as
}

@Test func theNameIsNoPartOfAMandarinRequest() {
    let jarvis = WakeName("Jarvis")
    for text in ["Hey Javis帮我打开备忘录。", "Key Jarvis帮我打开备忘录。", "Ky Jarvis，帮我打开备忘录。", "黑 Jarvis帮我打开备忘录。", "嘿贾维斯，帮我打开备忘录。", "High Jarvis 帮我打开备忘录。", "Jarvis帮我打开备忘录。"] {
        #expect(jarvis.rest(ofChinese: text) == "帮我打开备忘录。", "\(text)")
    }
    for text in ["打开 Jarvis的设置", "Chrome打不开了", "打开 Safari", "Hey Jarvis", "帮我告诉 Jarvis", "OK，所以我来自福建"] { #expect(jarvis.rest(ofChinese: text) == nil, "\(text)") }
    #expect(WakeName("Nova").rest(ofChinese: "Hey Nova打开备忘录") == "打开备忘录" && WakeName("Nova").rest(ofChinese: "嘿贾维斯，打开备忘录") == nil)
}

extension SharedAgentTests {
    /// English is as quick as before: the first look and instant commands never wait for the Mandarin recognizer.
    @MainActor @Test func onlyWhatMayBeMandarinWaitsForTheOtherRecognizer() async throws {
        let speech = ChineseSpeech.shared, before = (ChineseSpeech.hear, OwnWords.english, AppSettings.shared.understandChinese)
        defer { (ChineseSpeech.hear, OwnWords.english, AppSettings.shared.understandChinese) = before; speech.pretend(ready: false) }
        var english = "打开备王路", asked = 0
        OwnWords.english = { _ in english }
        ChineseSpeech.hear = { _ in asked += 1; return Heard(text: "打开备忘录", confidence: 0.95) }
        let sound = [Float](repeating: 0.1, count: 16_000)
        func heard(hasty: Bool) async -> String? { await OwnWords().words(in: sound, isHasty: hasty).text }

        (AppSettings.shared.understandChinese, asked, OwnWords.wasMandarin) = (false, 0, false)
        speech.pretend(ready: true)
        #expect(await heard(hasty: false) == "打开备王路" && asked == 0)   // switched off, nothing is different
        AppSettings.shared.understandChinese = true
        #expect(await heard(hasty: true) == "打开备忘录" && asked == 1)
        #expect(await heard(hasty: false) == "打开备忘录")
        english = "Dark high bay wang loo."
        #expect(await heard(hasty: true) == "打开备忘录")   // it was spoken last
        (asked, OwnWords.wasMandarin) = (0, false)
        #expect(await heard(hasty: true) == english && asked == 0)
        #expect(await heard(hasty: false) == "打开备忘录")
        // The second look doesn't take the first one's word for it, even if nothing was added.
        let ear = OwnWords()
        OwnWords.wasMandarin = false
        #expect(await ear.words(in: sound, isHasty: true).text == english)
        #expect(await ear.words(in: sound).text == "打开备忘录")
        Session.shared.phase = .idle
        english = "Scroll down."
        #expect(await heard(hasty: false) == english)
        ChineseSpeech.hear = { _ in throw ToolError.failed("broken") }
        english = "Write a poem about the sea."
        #expect(await heard(hasty: false) == english)
    }
}

extension SharedAgentTests {
    /// Sound played into the microphone's path in real time, with both real recognizers and a Claude that never answers.
    /// Opt-in: AURAFALL_E2E=1 swift test --filter e2eMandarinAtTheMac. With AURAFALL_CLIPS=folder also the recordings in it, whose names begin with zh or en.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1")) func e2eMandarinAtTheMac() async throws {
        let settings = AppSettings.shared, session = Session.shared, voice = Voice.shared, locked = Voice.isScreenLocked, silent = try makeSilentClaude()
        let before = (settings.claudePath, settings.understandChinese, settings.wakeByName, settings.speakReplies)
        (settings.claudePath, settings.understandChinese, settings.wakeByName, settings.speakReplies, Agent.sharesScreen) = (silent.path, ProcessInfo.processInfo.environment["AURAFALL_NO_CHINESE"] == nil, true, false, false)
        Voice.isScreenLocked = { false }
        ChineseSpeech.shared.applySetting()
        defer {
            voice.stop(); Agent.shared.interrupt()
            (settings.claudePath, settings.understandChinese, settings.wakeByName, settings.speakReplies) = before
            Voice.isScreenLocked = locked; session.phase = .idle; ChineseSpeech.shared.applySetting()
            try? FileManager.default.removeItem(at: silent)
        }
        #expect(await AppControl.waitUntil(20) { ChineseSpeech.shared.state == .ready || !settings.understandChinese })
        await Dictation.shared.load()
        _ = try? await ChineseSpeech.recognize([Float](repeating: 0, count: 16_000))
        /// What was sent, how long after the voice ended, and what the bar showed last.
        func play(_ sound: [Float]) async throws -> (sent: String?, after: Double, shown: String, firstShown: Double) {
            Agent.shared.interrupt()
            (session.phase, session.transcript, session.input) = (.idle, [], "")
            #expect(await voice.prepare())
            session.micOn = true
            let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!, frames = 512, lead = 8_000
            let all = [Float](repeating: 0, count: lead) + sound + [Float](repeating: 0, count: 64_000), began = Date(), end = Double(lead + sound.count) / 16_000
            var shown = "", firstShown = 0.0
            for n in 0..<all.count / frames {
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
                buffer.frameLength = AVAudioFrameCount(frames)
                for i in 0..<frames { buffer.floatChannelData![0][i] = all[n * frames + i] + Float.random(in: -0.001...0.001) }
                voice.tap.ingest(buffer)
                if !session.input.isEmpty { (shown, firstShown) = (session.input, firstShown == 0 ? Date().timeIntervalSince(began) : firstShown) }
                if let sent = session.transcript.last(where: { $0.hasPrefix("You: ") }) { voice.stop(); return (String(sent.dropFirst(5)), Date().timeIntervalSince(began) - end, shown, firstShown) }
                try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 16_000 - Date().timeIntervalSince(began))))
            }
            voice.stop()
            return (nil, 0, shown, firstShown)
        }
        func report(_ name: String, _ wanted: String, _ r: (sent: String?, after: Double, shown: String, firstShown: Double)) { print("MAC\t\(name)\t\(wanted)\t→ \(r.sent ?? "NOTHING")\t\(String(format: "%+.2f", r.after))\tbar at \(String(format: "%.2f", r.firstShown)): \(r.shown)") }
        if let folder = ProcessInfo.processInfo.environment["AURAFALL_CLIPS"] {
            for url in try FileManager.default.contentsOfDirectory(at: URL(filePath: folder), includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) where url.pathExtension == "wav" {
                settings.understandChinese = !url.lastPathComponent.contains("-off")
                report(url.deletingPathExtension().lastPathComponent, "", try await play(try #require(Wave.decode(Data(contentsOf: url)))))
            }
            return
        }
        let name = try spoken("Hey Jarvis", by: "Samantha")
        for (say, by, first, wanted) in [("帮我打开备忘录，写一下明天要买牛奶", "Tingting", [], "备忘录"), ("今天天气怎么样", "Tingting", [], "今天天气怎么样"), ("今天天气怎么样", "Tingting", name, "今天天气怎么样"),
                                         ("我想知道下个星期从波士顿到纽约的火车票多少钱，还有哪一班最早，然后帮我把结果写进备忘录里面", "Tingting", [], "火车票"), ("write a short poem about the sea", "Samantha", [], "poem")] as [(String, String, [Float], String)] {
            let result = try await play(first + (try spoken(say, by: by)))
            report(by, say, result)
            #expect(result.sent?.contains(wanted) == true && result.sent?.localizedCaseInsensitiveContains("jarvis") == false && result.after < 3)
        }
    }
}
