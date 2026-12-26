import AVFoundation
import CoreAudio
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
    for said in ["Stop.", "Please stop.", "Okay, stop it!", "No, no, wait. Stop.", "stop stop stop", "Stop what you're doing", "Hey Aurafall, stop"] {
        #expect(Voice.isStopCommand(said), "\(said)")
    }
    for said in ["stop the music", "Don't stop.", "find a bus stop", "Wait.", "when it's done, stop the server", ""] {
        #expect(!Voice.isStopCommand(said), "\(said)")
    }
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
func spoken(_ text: String, by voice: String, rate: Int = 175) throws -> [Float] {
    // Kept for the next run, as the Mac takes a second or more for each.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aurafall-voices")
    let url = folder.appendingPathComponent("\(voice) \(rate) \(text.prefix(180)).aiff".replacingOccurrences(of: "/", with: "-"))
    if !FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let draft = folder.appendingPathComponent("\(UUID().uuidString).aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", voice, "-r", "\(rate)", "-o", draft.path, text]
        try say.run(); say.waitUntilExit()
        try? FileManager.default.moveItem(at: draft, to: url)
    }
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

/// Changes the speakers' sample rate and back, which stops every sound engine just as connecting AirPods does.
private func disturbOutput() async throws {
    func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress { .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0) }
    var output = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size), device = address(kAudioHardwarePropertyDefaultOutputDevice)
    try #require(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &device, 0, nil, &size, &output) == noErr)
    var rate = address(kAudioDevicePropertyNominalSampleRate), original = 0.0, other = 44_100.0
    size = UInt32(MemoryLayout<Double>.size)
    try #require(AudioObjectGetPropertyData(output, &rate, 0, nil, &size, &original) == noErr && original != other)
    AudioObjectSetPropertyData(output, &rate, 0, nil, size, &other)
    try await Task.sleep(for: .milliseconds(300))
    AudioObjectSetPropertyData(output, &rate, 0, nil, size, &original)
}

/// Needs a microphone; what it hears is thrown away. Opt-in: AURAFALL_E2E=1 swift test --filter e2eSoundDevice
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eSoundDeviceChangesAreSurvived() async throws {
    let clock = ContinuousClock(), text = "This is the first sentence of the reply. This is the second sentence of the reply. And this is the last one."
    await NaturalVoice.shared.load()
    let whole = try await clock.measure { try await NaturalVoice.shared.play(text, voice: "af_heart", volume: 0) }
    let playing = Task { try await clock.measure { try await NaturalVoice.shared.play(text, voice: "af_heart", volume: 0) } }
    try await Task.sleep(for: .seconds(3))
    try await disturbOutput()
    let disturbed = try await playing.value
    print("DEVICE reply: \(whole) undisturbed, \(disturbed) disturbed")
    #expect(disturbed > whole && disturbed < whole * 2)

    try Voice.shared.openMicrophone()
    defer { Voice.shared.stop() }
    try await Task.sleep(for: .seconds(1))
    #expect(!Voice.shared.tap.takeSamples().isEmpty)
    try await disturbOutput()
    try await Task.sleep(for: .seconds(1.5))
    _ = Voice.shared.tap.takeSamples()
    try await Task.sleep(for: .milliseconds(500))
    let after = Voice.shared.tap.takeSamples().count
    print("DEVICE mic: \(after) samples in 0.5 s after the change")
    #expect(after > 4_000)
}

/// Says a reply out loud and checks that the microphone hears the words. Opt-in: AURAFALL_E2E=1 swift test --filter e2eRepliesAreAudible
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eRepliesAreAudible() async throws {
    await NaturalVoice.shared.load()
    #expect(await Parakeet.shared.load())
    try Voice.shared.openMicrophone()
    defer { Voice.shared.stop() }
    Voice.shared.tap.keepEverything()
    try await NaturalVoice.shared.play("I replied to Sam and moved the meeting to three thirty.", voice: "af_bella")
    let heard = await Parakeet.shared.transcribe(Voice.shared.tap.takeSamples()) ?? ""
    print("AUDIBLE heard: \(heard)")
    // A noisy room garbles a word or two. If nothing is heard, check whether the Mac is muted or silent in every app.
    #expect(heard.contains("replied") && heard.contains("meeting"))
}

/// A tenth of a second of tone.
private func sound(_ level: Float) throws -> AVAudioPCMBuffer {
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!, frameCapacity: 4800))
    buffer.frameLength = 4800
    for i in 0..<4800 { buffer.floatChannelData![0][i] = sin(Float(i) * 0.05) * level }
    return buffer
}

@Test func noticesWhenSomeoneStartsTalking() throws {
    let tap = AudioTap(), calls = LiveTexts()
    tap.onVoice = { calls.add("voice") }
    for _ in 0..<20 { tap.ingest(try sound(0.02)) }   // a loud fan
    #expect(calls.all.isEmpty)
    for _ in 0..<5 { tap.ingest(try sound(0.3)) }
    #expect(calls.all.count == 1)
    _ = tap.takeSamples()                             // that request was sent; the next one counts again
    tap.ingest(try sound(0.02)); tap.ingest(try sound(0.3))
    #expect(calls.all.count == 2)
}

@MainActor @Test func secondLookOnlyMattersIfTheWordsDiffer() {
    #expect(Voice.sameWords("Open localhost3000 in Chrome.", "open localhost 3000 in Chrome"))
    #expect(!Voice.sameWords("Run the tests.", "Run the test."))
    #expect(!Voice.sameWords("Open Notes", nil))
}

@Test func quietStartsWhenTheVoiceStops() async throws {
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
func audio(_ parts: [(String, silence: Double)], by voice: String = "Samantha") throws -> (samples: [Float], voiceEnd: Double) {
    var samples: [Float] = [], voiceEnd = 0.0
    for part in parts {
        let path = NSTemporaryDirectory() + "aurafall-\(UUID()).wav", say = Process()
        defer { try? FileManager.default.removeItem(atPath: path) }
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", voice, "-o", path, "--data-format=LEF32@24000", part.0]
        try say.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if say.isRunning { say.terminate() } }   // it can freeze on an overloaded Mac
        say.waitUntilExit()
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

/// Short spoken commands and "stop", which must not wait for the live text, and noises, which must do nothing. Opt-in: AURAFALL_E2E=1 swift test --filter e2eShortCommands
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eShortCommandsActAtOnce() async throws {
    Agent.sharesScreen = false
    AppSettings.shared.speakReplies = false
    let mac = PretendMac(), session = Session.shared, voice = Voice.shared, command = "check my notes"
    Tools.standIn = { await mac.run($0, $1) }
    Routine.learn(Routine(request: command, steps: [["tool": "open_app", "args": ["name": "Notes"]]], say: "Here they are."))
    session.phase = .idle
    await Parakeet.shared.load()
    #expect(await voice.prepare())
    session.micOn = true
    defer { voice.stop(); Agent.shared.interrupt(); Routine.forget(command); Tools.standIn = nil; AppSettings.shared.speakReplies = true; session.phase = .idle }
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512
    /// Plays it with room noise in real time; returns when `isDone` first held, in seconds after the voice ended.
    func play(_ samples: [Float], voiceEnd: Double, until isDone: () -> Bool) async throws -> Double? {
        let began = Date()
        var at: Double?
        for n in 0..<samples.count / frames {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames { buffer.floatChannelData![0][i] = samples[n * frames + i] + Float.random(in: -0.002...0.002) }
            voice.tap.ingest(buffer)
            if at == nil, isDone() { at = Date().timeIntervalSince(began) - voiceEnd }
            try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 24_000 - Date().timeIntervalSince(began))))
        }
        return at
    }
    var times: [Double] = []
    for lead in [1.0, 0.3, 0.55, 0.8] {   // the live text comes about once a second, so start at different moments
        let (spoken, end) = try audio([(command, silence: 3)])
        times.append(try #require(try await play([Float](repeating: 0, count: Int(lead * 24_000)) + spoken, voiceEnd: lead + end) { session.isWorking }))
    }
    // Knocks and a hiss: nothing may be sent.
    let sent = session.transcript
    let noises = [0.05, 0.4, 0.15].flatMap { seconds in (0..<Int(seconds * 24_000)).map { _ in Float.random(in: -0.3...0.3) } + [Float](repeating: 0, count: 26_400) }
    #expect(try await play(noises, voiceEnd: 0) { session.transcript != sent || session.isWorking || session.startedEarly } == nil)
    print("SHORT command", times.map { String(format: "%+.2f", $0) })
    #expect(times.max()! < 0.8)
    // "Stop" while it works, and while it waits for an answer.
    for (words, phase) in [("stop", Phase.thinking), ("okay, stop it", .acting("Typing")), ("please stop", .asking("Which file?"))] {
        #expect(await voice.prepare())
        (session.micOn, session.phase) = (true, phase)
        let (stop, stopEnd) = try audio([(words, silence: 1.5)])
        let asked = phase == .asking("Which file?") ? Task { await session.ask("Which file?") } : nil
        let stopped = try await play(stop, voiceEnd: stopEnd) { session.phase == .idle }
        print("SHORT", words, stopped.map { String(format: "%+.2f", $0) } ?? "never")
        #expect(stopped ?? 9 < 0.8)
        if stopped != nil, let asked { #expect(await asked.value.contains("stopped the session")) }
    }
}
