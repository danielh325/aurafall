import AVFoundation
import Foundation
import Testing
@testable import Aurafall

@Test func resamplesMicAudioTo16kMono() throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
    buffer.frameLength = 48_000
    for ch in 0..<2 {
        for i in 0..<48_000 { buffer.floatChannelData![ch][i] = sin(Float(i) * 2 * .pi * 440 / 48_000) * 0.5 }
    }
    let samples = Parakeet.resample(buffer)
    #expect(abs(samples.count - 16_000) < 200)
    #expect(samples.map(abs).max()! > 0.3)   // signal survives the downmix
}

@Test func transcribesOnlyTheVoice() {
    func sound(_ seconds: Double, _ level: Float) -> [Float] { (0..<Int(seconds * 16_000)).map { sin(Float($0) * 0.1) * level } }
    let trimmed = Parakeet.trimSilence(sound(5, 0.001) + sound(1, 0.3) + sound(0.5, 0) + sound(1, 0.3) + sound(3, 0.001))
    #expect(abs(Double(trimmed.count) / 16_000 - 3.1) < 0.1)   // both words, the gap between them and 0.3 s either side
    #expect(Parakeet.trimSilence([]).isEmpty)
}

@MainActor @Test func recognizesSpokenStop() {
    #expect(Voice.isStopCommand("Stop."))
    #expect(!Voice.isStopCommand("stop the music"))
}

/// Real Parakeet on synthesized speech: what it hears and how long it takes. Opt-in: AURAFALL_E2E=1 swift test --filter e2eParakeet
@Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eParakeetTranscribesSpeech() async throws {
    let sentences: [(say: String, words: [String])] = [
        ("stop", ["stop"]), ("undo that", ["undo"]), ("scroll down", ["scroll", "down"]), ("open notes", ["open", "notes"]),
        ("open safari and go to apple dot com", ["safari", "apple.com"]),
        ("open cursor, then go to local host three thousand and scroll down", ["cursor", "host", "scroll"]),
        ("in the terminal commit everything with the message fix checkout total, push it, and then open the repo on GitHub", ["terminal", "commit", "checkout", "push", "github"]),
        ("tell the dev channel on Slack that the checkout fix is live, and then go back to Cursor", ["channel", "slack", "checkout", "live", "cursor"]),
        ("find the email from Maya about the budget and tell me what she wants me to do by Friday, and if it is urgent write a short reply that says I will look at it tonight, and then put a reminder in my calendar for tomorrow morning at nine",
         ["maya", "budget", "friday", "urgent", "reply", "tonight", "reminder", "calendar", "tomorrow"]),
    ]
    #expect(await Parakeet.shared.load())
    var missed = 0, times: [Double] = []
    for voice in ["Samantha", "Daniel", "Karen"] {
        for noise in [Float(0), 0.02] {
            for (say, words) in sentences {
                let samples = try spoken(say, by: voice).map { $0 + Float.random(in: -1...1) * noise }
                let start = Date(), text = await Parakeet.shared.transcribe(samples)?.lowercased() ?? ""
                times.append(Date().timeIntervalSince(start))
                let gone = words.filter { !text.contains($0) }
                missed += gone.count
                print(String(format: "HEARD %.3f s for %.1f s", times.last!, Double(samples.count) / 16_000), voice, noise, gone.isEmpty ? "ok" : "MISSED \(gone)", text)
            }
        }
    }
    print(String(format: "HEARD total: missed %d words, median %.3f s, slowest %.3f s", missed, times.sorted()[times.count / 2], times.max()!))
    #expect(missed <= 3)
}

/// 16 kHz samples of a Mac voice saying something.
private func spoken(_ text: String, by voice: String) throws -> [Float] {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("aurafall-\(UUID().uuidString).aiff")
    defer { try? FileManager.default.removeItem(at: url) }
    let say = Process()
    say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    say.arguments = ["-v", voice, "-o", url.path, text]
    try say.run(); say.waitUntilExit()
    let file = try AVAudioFile(forReading: url)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: buffer)
    return Parakeet.resample(buffer)
}

@Test func bestVoiceWins() {
    #expect(Speaker.rank(.premium, "en-GB", "Serena") > Speaker.rank(.enhanced, "en-US", "Samantha"))
    #expect(Speaker.rank(.enhanced, "en-AU", "Lee") > Speaker.rank(.default, "en-US", "Samantha"))
    #expect(Speaker.rank(.default, "en-US", "Samantha") > Speaker.rank(.default, "en-US", "Fred"))
}

@MainActor @Test func everyOfferedVoiceLoads() {
    #expect(!Speaker.voices().isEmpty)
    #expect(Speaker.voices().allSatisfy { !$0.identifier.contains("siri") })
    #expect(Speaker.voice(chosen: "no.such.voice") != nil)
}

@Test func micIsDeafWhileAurafallTalks() throws {
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!, frameCapacity: 4800))
    buffer.frameLength = 4800
    let tap = AudioTap()
    tap.setMuted(true); tap.ingest(buffer)
    #expect(tap.takeSamples().isEmpty)
    tap.setMuted(false); tap.ingest(buffer)
    #expect(!tap.takeSamples().isEmpty)
}

@Test func onlyUsefulInstantRepliesAreSpoken() {
    #expect(QuickRoute.openApp("Notes").isSpoken)
    #expect(!QuickRoute.scroll(1).isSpoken)
}

@Test func savedVoiceChoicePicksTheRightEngine() {
    #expect(NaturalVoice.id(chosen: "") == "af_heart")
    #expect(NaturalVoice.id(chosen: "am_michael") == "am_michael")
    #expect(NaturalVoice.id(chosen: "com.apple.voice.compact.en-US.Samantha") == nil)
}

/// Real Kokoro speech, checked by transcribing it back, then played silently. Opt-in: AURAFALL_E2E=1 swift test --filter e2eKokoro
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eKokoroSpeaksClearly() async throws {
    let clock = ContinuousClock()
    await Parakeet.shared.load()
    print("Kokoro load: \(await clock.measure { await NaturalVoice.shared.load() })")
    #expect(NaturalVoice.shared.state == .ready)
    for (text, voice) in [("I replied to Sam and moved the meeting to 3:30.", "af_heart"), ("Done.", "af_bella"),
                          ("I opened Safari and searched for flights. The cheapest one is $240 on Friday.", "am_michael")] {
        let start = clock.now
        var samples: [Float] = [], first: Duration?
        for try await part in NaturalVoice.shared.synthesize(text, voice: voice) { first = first ?? clock.now - start; samples += part.samples }
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(from: samples, count: samples.count)
        let heard = await Parakeet.shared.transcribe(Parakeet.resample(buffer))
        print("Kokoro \(voice): first sound \(first!), all \(clock.now - start), \(Double(samples.count) / 24_000) s, peak \(samples.map(abs).max()!), heard: \(heard ?? "nil")")
        #expect(samples.count > 6_000)
    }
    print("Kokoro silent play of a short line: \(try await clock.measure { try await NaturalVoice.shared.play("All done.", voice: "af_heart", volume: 0) })")
    let playing = Task { try await NaturalVoice.shared.play("This sentence is long enough that it should be cut off well before it ends.", voice: "af_heart", volume: 0) }
    try await Task.sleep(for: .milliseconds(700))
    playing.cancel()
    print("Kokoro stop: \(await clock.measure { _ = await playing.result })")
}

@Test func quietStartsWhenTheVoiceStops() async throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    func sound(_ level: Float) throws -> AVAudioPCMBuffer {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        buffer.frameLength = 4800
        for i in 0..<4800 { buffer.floatChannelData![0][i] = sin(Float(i) * 0.05) * level }
        return buffer
    }
    let tap = AudioTap()
    for _ in 0..<300 { tap.ingest(try sound(0.001)) }   // 30 s with the mic on before anyone speaks
    #expect(tap.samplesSoFar().count <= 16 * 16_000)
    tap.keepEverything()
    tap.ingest(try sound(0.5))
    #expect(tap.quietTime < 0.1)
    try await Task.sleep(for: .milliseconds(200))
    tap.ingest(try sound(0.01))   // room noise
    #expect(tap.quietTime >= 0.2)
    tap.ingest(try sound(0.3))
    #expect(tap.quietTime < 0.1)
}

/// Speech played into the recognizer in real time: how soon the live text and the quiet follow the voice. Opt-in: AURAFALL_E2E=1 swift test --filter e2eLiveSpeech
@Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"), arguments: [
    "open notes", "star the email from Maya", "find the email from Maya about the budget and tell me what she wants me to do by Friday",
])
func e2eLiveSpeechKeepsUp(_ sentence: String) async throws {
    let path = "/tmp/af-live-\(sentence.count).aiff"
    let say = Process()
    say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    say.arguments = ["-o", path, sentence]
    try say.run(); say.waitUntilExit()
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let rate = file.processingFormat.sampleRate, spoken = Double(file.length) / rate, frames = AVAudioFrameCount(rate / 47)
    let whole = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: whole)
    let voice = UnsafeBufferPointer(start: whole.floatChannelData![0], count: Int(whole.frameLength))
    let voiceEnds = Double(voice.lastIndex { abs($0) > 0.02 } ?? 0) / rate
    let tap = AudioTap(), texts = LiveTexts()
    let partials = try #require(await AnalyzerPartials.make { texts.add($0) })
    tap.reset(sink: partials)
    texts.start = Date().addingTimeInterval(voiceEnds)   // times below count from the end of the voice
    let began = Date()
    var n = 0, longestQuiet = 0.0
    while Date().timeIntervalSince(began) < spoken + 3 {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        let from = n * Int(frames)
        for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = from + i < voice.count ? voice[from + i] : 0 }
        tap.ingest(buffer)
        n += 1
        if n > 20, Date().timeIntervalSince(began) < voiceEnds - 0.1 { longestQuiet = max(longestQuiet, tap.quietTime) }
        try await Task.sleep(for: .seconds(max(0, Double(n) / 47 - Date().timeIntervalSince(began))))
    }
    let clock = ContinuousClock()
    await Parakeet.shared.load()
    var final: String?
    let took = await clock.measure { final = await Parakeet.shared.transcribe(tap.samplesSoFar()) }
    print("LIVE \"\(sentence)\" voice \(voiceEnds) s, longest quiet inside \(longestQuiet)\nLIVE   texts \(texts.all.map { String(format: "%+.2f", $0.0) + " " + $0.1.suffix(24) })\nLIVE   transcript \(took) \(final ?? "nil")")
    #expect(longestQuiet < 0.5 && tap.quietTime > 2)
}

final class LiveTexts: @unchecked Sendable {
    private let lock = NSLock()
    private var heard: [(Double, String)] = []
    var start = Date()
    func add(_ text: String) { lock.withLock { heard.append((Date().timeIntervalSince(start), text)) } }
    var all: [(Double, String)] { lock.withLock { heard } }
}

/// The whole way from speech to Claude's first action, with audio fed in instead of the microphone. Opt-in: AURAFALL_E2E=1 swift test --filter e2eSpokenRequest
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eSpokenRequestActsAtOnce() async throws {
    Agent.sharesScreen = false
    AppSettings.shared.speakReplies = false
    defer { AppSettings.shared.speakReplies = true }
    let session = Session.shared, voice = Voice.shared
    try MCPServer.shared.start()
    session.phase = .idle
    Agent.shared.prewarm()
    #expect(await voice.prepare())
    session.micOn = true
    defer { voice.stop(); Agent.shared.interrupt() }

    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    try await Task.sleep(for: .seconds(8))
    for parts in [[("set the status label to banana", silence: 7.0)],
                  [("set the status label to banana", silence: 0.55), ("no, set it to cherry instead", silence: 7.0)],
                  [("set the status label to melon", silence: 7.0)]] {
        let (samples, voiceEnd) = try audio(parts)
        let began = Date(), sentBefore = session.transcript.filter { $0.hasPrefix("You:") }.count
        var events: [String] = [], n = 0
        func event(_ name: String) { if !events.contains(where: { $0.hasSuffix(name) }) { events.append(String(format: "%+.2f ", Date().timeIntervalSince(began) - voiceEnd) + name) } }
        let frames = 512
        while n * frames < samples.count {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames { buffer.floatChannelData![0][i] = n * frames + i < samples.count ? samples[n * frames + i] : 0 }
            voice.tap.ingest(buffer)
            n += 1
            if session.startedEarly { event("head start") }
            switch session.phase {
            case .thinking: event("request accepted")
            case .acting(let label): event("request accepted"); if label != "Working" { event("did: \(label)") }
            case .idle where events.contains { $0.contains("did:") }: event("finished")
            default: break
            }
            try await Task.sleep(for: .seconds(max(0.001, Double(n * frames) / 24_000 - Date().timeIntervalSince(began))))
        }
        let requests = session.transcript.filter { $0.hasPrefix("You:") }.dropFirst(sentBefore)
        print("SPOKEN \(parts.map(\.0)) -> \(Array(requests))\nSPOKEN   \(events)")
        #expect(requests.count == 1 && events.filter { $0.contains("did:") }.count == 1)
    }
}

/// Spoken parts with the silences between them, at 24 kHz.
private func audio(_ parts: [(String, silence: Double)]) throws -> (samples: [Float], voiceEnd: Double) {
    var samples: [Float] = [], voiceEnd = 0.0
    for (i, part) in parts.enumerated() {
        let path = "/tmp/af-part\(i).wav", say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", path, "--data-format=LEF32@24000", part.0]
        try say.run(); say.waitUntilExit()
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let voice = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        let spoken = voice[...(voice.lastIndex { abs($0) > 0.02 } ?? 0)]
        samples += spoken
        voiceEnd = Double(samples.count) / 24_000
        samples += [Float](repeating: 0, count: Int(part.silence * 24_000))
    }
    return (samples, voiceEnd)
}

/// A developer's chain, spoken: real voice pipeline and Claude, pretend Mac. Opt-in: AURAFALL_E2E=1 swift test --filter e2eSpokenChain
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eSpokenChainIsDoneQuickly() async throws {
    AppSettings.shared.speakReplies = false
    let mac = PretendMac(), session = Session.shared, voice = Voice.shared
    Tools.standIn = { await mac.run($0, $1) }
    try MCPServer.shared.start()
    session.phase = .idle
    Agent.clearHistory()
    Agent.shared.prewarm()
    #expect(await voice.prepare())
    session.micOn = true
    defer { voice.stop(); Agent.shared.interrupt(); Agent.clearHistory(); Tools.standIn = nil; AppSettings.shared.speakReplies = true }
    try await Task.sleep(for: .seconds(8))
    let (samples, voiceEnd) = try audio([("open the terminal, run npm run dev, and then open local host three thousand in Chrome", silence: 14)])
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512, began = Date()
    var n = 0
    while n * frames < samples.count {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames { buffer.floatChannelData![0][i] = n * frames + i < samples.count ? samples[n * frames + i] : 0 }
        voice.tap.ingest(buffer)
        n += 1
        try await Task.sleep(for: .seconds(max(0.001, Double(n * frames) / 24_000 - Date().timeIntervalSince(began))))
    }
    print("SPOKENCHAIN heard \(session.transcript.filter { $0.hasPrefix("You:") })\nSPOKENCHAIN after the voice ended:",
          mac.log.map { String(format: "%+.2f ", $0.at.timeIntervalSince(began) - voiceEnd) + $0.name + " " + $0.detail.prefix(24) }, session.reply ?? "nil")
    #expect(mac.shell.isServing && mac.page.contains("localhost:3000"))
}
