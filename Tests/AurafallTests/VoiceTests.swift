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
    let samples = Dictation.resample(buffer)
    #expect(abs(samples.count - 16_000) < 200)
    #expect(samples.map(abs).max()! > 0.3)   // signal survives the downmix
}

@MainActor @Test func claudeAlsoGetsWhatTheOtherRecognizerHeard() {
    #expect(Voice.other("Pull the review", than: "Pool the review.") == "Pull the review")
    #expect(Voice.other("pull the review", than: "Pull the review.") == nil)
    #expect(Voice.other("Pull", than: "Pull the review and merge it.") == nil)   // the rest is only late
    #expect(Voice.other("", than: "Stop.") == nil)
}

@MainActor @Test func recognizesSpokenStop() {
    for said in ["Stop.", "Please stop.", "Okay, stop it!", "No, no, wait. Stop.", "stop stop stop", "Stop what you're doing", "Hey Aurafall, stop"] {
        #expect(Voice.isStopCommand(said), "\(said)")
    }
    for said in ["stop the music", "Don't stop.", "find a bus stop", "Wait.", "when it's done, stop the server", ""] {
        #expect(!Voice.isStopCommand(said), "\(said)")
    }
}

/// The real model on synthesized speech: what it hears and how long it takes. Opt-in: AURAFALL_E2E=1 swift test --filter e2eDictation
@Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eDictationTranscribesSpeech() async throws {
    let sentences: [(say: String, words: [String])] = [
        ("stop", ["stop"]), ("undo that", ["undo"]), ("scroll down", ["scroll", "down"]), ("open notes", ["open", "notes"]),
        ("open safari and go to apple dot com", ["safari", "apple.com"]),
        ("open cursor, then go to local host three thousand and scroll down", ["cursor", "host", "scroll"]),
        ("in the terminal commit everything with the message fix checkout total, push it, and then open the repo on GitHub", ["terminal", "commit", "checkout", "push", "github"]),
        ("tell the dev channel on Slack that the checkout fix is live, and then go back to Cursor", ["channel", "slack", "checkout", "live", "cursor"]),
        ("find the email from Maya about the budget and tell me what she wants me to do by Friday, and if it is urgent write a short reply that says I will look at it tonight, and then put a reminder in my calendar for tomorrow morning at nine",
         ["maya", "budget", "friday", "urgent", "reply", "tonight", "reminder", "calendar", "tomorrow"]),
    ]
    #expect(await Dictation.shared.load())
    var missed = 0, times: [Double] = []
    for voice in ["Samantha", "Daniel", "Karen"] {
        for noise in [Float(0), 0.02] {
            for (say, words) in sentences {
                let samples = try spoken(say, by: voice).map { $0 + Float.random(in: -1...1) * noise }
                let start = Date(), text = await Dictation.shared.transcribe(samples)?.lowercased() ?? ""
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
func spoken(_ text: String, by voice: String, rate: Int = 175) throws -> [Float] { Dictation.resample(try recording(of: text, by: voice, rate: rate)) }

private let recordingsAtOnce = DispatchSemaphore(value: 4)   // the Mac's voice froze with ten

/// Kept for the next run, as the Mac takes a second or more for each, and much longer when it is overloaded.
private func recording(of text: String, by voice: String, rate: Int) throws -> AVAudioPCMBuffer {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aurafall-voices")
    let url = folder.appendingPathComponent("\(voice) \(rate) \(text.prefix(180)).aiff".replacingOccurrences(of: "/", with: "-"))
    if !FileManager.default.fileExists(atPath: url.path) {
        recordingsAtOnce.wait()
        defer { recordingsAtOnce.signal() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let draft = folder.appendingPathComponent("\(UUID().uuidString).aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", voice, "-r", "\(rate)", "-o", draft.path, text]
        try say.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { if say.isRunning { say.terminate() } }   // it can freeze on an overloaded Mac
        say.waitUntilExit()
        try #require(say.terminationStatus == 0, "the Mac's voice froze")
        try? FileManager.default.moveItem(at: draft, to: url)
    }
    let file = try AVAudioFile(forReading: url)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: buffer)
    return buffer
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
    await Dictation.shared.load()
    print("Kokoro load: \(await clock.measure { await NaturalVoice.shared.load() })")
    #expect(NaturalVoice.shared.state == .ready)
    for (text, voice) in [("I replied to Sam and moved the meeting to 3:30.", "af_heart"), ("Done.", "af_bella"),
                          ("I opened Safari and searched for flights. The cheapest one is $240 on Friday.", "am_michael")] {
        let start = clock.now
        var samples: [Float] = [], first: Duration?
        for try await part in NaturalVoice.shared.synthesize(text, voice: voice) { first = first ?? clock.now - start; samples += part }
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(from: samples, count: samples.count)
        let heard = await Dictation.shared.transcribe(Dictation.resample(buffer))
        print("Kokoro \(voice): first sound \(first!), all \(clock.now - start), \(Double(samples.count) / 24_000) s, peak \(samples.map(abs).max()!), heard: \(heard ?? "nil")")
        #expect(samples.count > 6_000)
    }
    print("Kokoro silent play of a short line: \(try await clock.measure { try await NaturalVoice.shared.play(Script("All done."), voice: "af_heart", volume: 0) })")
    let playing = Task { try await NaturalVoice.shared.play(Script("This sentence is long enough that it should be cut off well before it ends."), voice: "af_heart", volume: 0) }
    try await Task.sleep(for: .milliseconds(700))
    let resume = try #require(NaturalVoice.pauseForSpeech())
    #expect(NaturalVoice.pauseForSpeech() == nil)
    resume()
    #expect(NaturalVoice.pauseForSpeech() != nil)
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
    let whole = try await clock.measure { try await NaturalVoice.shared.play(Script(text), voice: "af_heart", volume: 0) }
    let playing = Task { try await clock.measure { try await NaturalVoice.shared.play(Script(text), voice: "af_heart", volume: 0) } }
    try await Task.sleep(for: .seconds(3))
    try await disturbOutput()
    let disturbed = try await playing.value
    print("DEVICE reply: \(whole) undisturbed, \(disturbed) disturbed")
    #expect(disturbed > whole && disturbed < whole * 2)
    for _ in 0..<3 {   // stopping a reply once froze the whole app
        let stopped = Task { try await NaturalVoice.shared.play(Script(text), voice: "af_heart", volume: 0) }
        try await Task.sleep(for: .seconds(1.5))
        stopped.cancel()
        _ = await stopped.result
    }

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
    #expect(await Dictation.shared.load())
    try Voice.shared.openMicrophone()
    defer { Voice.shared.stop() }
    Voice.shared.tap.keepEverything()
    try await NaturalVoice.shared.play(Script("I replied to Sam and moved the meeting to three thirty."), voice: "af_bella")
    let heard = await Dictation.shared.transcribe(Voice.shared.tap.takeSamples()) ?? ""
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
    let start = tap.lastStart
    tap.ingest(try sound(0.3))
    #expect(tap.quietTime < 0.1 && tap.lastStart == start)
    try await Task.sleep(for: .seconds(AudioTap.longPause))
    tap.ingest(try sound(0.3))
    #expect(tap.lastStart > start && tap.lastStart == tap.lastLoud)   // though nobody looked during the pause
}

/// The end of a sentence is often mumbled. That still belongs to it, unless it may be others in the background.
@MainActor @Test func aMumbledEndBelongsToTheSentence() async throws {
    let request = "open the calendar for next week", remark = "did you see the game last night"
    await record([("Samantha", 175, request), ("Fred", 175, remark)])
    let clip = try spoken(request, by: "Samantha"), voice = clip.prefix((clip.lastIndex { abs($0) > 0.03 } ?? 0) + 1), loud = voice.count * 3 / 5, mumbled = voice.prefix(loud) + voice.dropFirst(loud).map { $0 * 0.1 }
    let others = try spoken(remark, by: "Fred").map { $0 * 0.1 }
    /// Where the voice was last taken for talking, in seconds after the loud part of the request.
    func end(after before: [Float]) throws -> Double {
        let tap = AudioTap(), sound = before + mumbled + [Float](repeating: 0, count: 16_000), format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        tap.onVoice = { [weak tap] in tap?.keepEverything() }   // as when it follows a request
        var end = 0
        for start in stride(from: 0, to: sound.count - 512, by: 512) {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)), last = tap.lastLoud
            buffer.frameLength = 512
            for i in 0..<512 { buffer.floatChannelData![0][i] = sound[start + i] }
            tap.ingest(buffer)
            if tap.lastLoud != last { end = start + 512 }
        }
        return Double(end - before.count - loud) / 16_000
    }
    let quiet = [Float](repeating: 0, count: 32_000), whole = Double(voice.count - loud) / 16_000
    #expect(abs(try end(after: quiet) - whole) < 0.1)
    #expect(try end(after: others) < 0.1)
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
    await Dictation.shared.load()
    var final: String?
    let took = await clock.measure { final = await Dictation.shared.transcribe(tap.samplesSoFar()) }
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
    let locked = Voice.isScreenLocked
    Voice.isScreenLocked = { false }
    defer { Voice.isScreenLocked = locked }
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
        let buffer = try #require(Dictation.convert(recording(of: part.0, by: voice, rate: 175), to: AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!))
        let voice = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        let spoken = voice[...(voice.lastIndex { abs($0) > 0.02 } ?? 0)]
        samples += spoken
        voiceEnd = Double(samples.count) / 24_000
        samples += [Float](repeating: 0, count: Int(part.silence * 24_000))
    }
    return (samples, voiceEnd)
}

/// Whole tasks, spoken: real voice pipeline and Claude, pretend Mac. Are they done right, and how soon after the last word?
/// Opt-in: AURAFALL_E2E=1 swift test --filter e2eSpokenChains   (AURAFALL_CHAINS=dev-server,ask-chatgpt says only those)
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eSpokenChainsAreDoneQuickly() async throws {
    let locked = Voice.isScreenLocked, session = Session.shared, voice = Voice.shared, agent = Agent.shared, settings = AppSettings.shared
    (Voice.isScreenLocked, settings.speakReplies) = ({ false }, false)
    defer { voice.stop(); agent.interrupt(); Agent.clearHistory(); (Tools.standIn, settings.speakReplies, Voice.isScreenLocked, session.phase) = (nil, true, locked, .idle) }
    if MCPServer.shared.port == 0 { try MCPServer.shared.start() }
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512
    let ids = ProcessInfo.processInfo.environment["AURAFALL_CHAINS"]?.components(separatedBy: ",")
        ?? ["dev-server", "side-by-side", "cursor-chat", "ask-chatgpt", "error-to-chatgpt", "slack-update", "point-where", "deploy-check", "site-first", "issue-to-slack", "pr-to-note"]
    for chain in (Chain.all + Chain.daily + Chain.pointing).filter({ ids.contains($0.id) }) {
        let mac = PretendMac(), cost = settings.usageWeekCost
        chain.given(mac)
        Tools.standIn = { await mac.run($0, $1) }
        agent.interrupt()
        Agent.clearHistory()
        Agent.record("User: Good morning, it's day \(UUID().uuidString.prefix(8)).")   // or its screenshots would still be in Claude's cache
        Routine.forgetAll()
        (session.phase, session.reply, session.transcript) = (.idle, nil, [])
        agent.prewarm()
        #expect(await AppControl.waitUntil(60) { !agent.warming })
        #expect(await voice.prepare())
        session.micOn = true
        let (spoken, spokenEnd) = try audio([(chain.says, silence: 1)]), lead = 0.5   // nobody speaks the moment the microphone opens
        let samples = [Float](repeating: 0, count: Int(lead * 24_000)) + spoken, voiceEnd = lead + spokenEnd, began = Date()
        var times: [String: Double] = [:], n = 0
        func at(_ name: String, _ date: Date = Date()) { if times[name] == nil { times[name] = date.timeIntervalSince(began) - voiceEnd } }
        while n * frames < samples.count || (session.isWorking || !session.transcript.contains { $0.hasPrefix("You:") }) && Date().timeIntervalSince(began) < voiceEnd + 60 {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames { buffer.floatChannelData![0][i] = n * frames + i < samples.count ? samples[n * frames + i] : 0 }
            voice.tap.ingest(buffer)
            n += 1
            if session.startedEarly { at("head start") }
            if session.transcript.contains(where: { $0.hasPrefix("You:") }) { at("accepted") }
            try await Task.sleep(for: .seconds(max(0.001, Double(n * frames) / 24_000 - Date().timeIntervalSince(began))))
        }
        at("replied")
        await AppControl.waitUntil(30) { !agent.isChecking }
        mac.actions.first.map { at("first action", $0.at) }
        mac.log.first { $0.at.timeIntervalSince(began) > voiceEnd }.map { at("first step after", $0.at) }
        mac.actions.last.map { at("last action", $0.at) }
        let isRight = chain.isDone(mac)
        print("SPOKENCHAIN \(chain.id)\t\(isRight ? "right" : "WRONG")\t" + times.sorted { $0.value < $1.value }.map { $0.key + String(format: " %+.2f", $0.value) }.joined(separator: "\t") + String(format: "\t$%.4f", settings.usageWeekCost - cost))
        print("SPOKENCHAIN \(chain.id)\t", session.transcript.filter { $0.hasPrefix("You:") }, mac.log.map { String(format: "%+.2f ", $0.at.timeIntervalSince(began) - voiceEnd) + $0.name + " " + $0.detail.prefix(24) }, session.reply ?? "nil")
        #expect(isRight, "\(chain.id)")
        voice.stop()
    }
}

/// Short spoken commands and "stop", which must not wait for the live text, and noises, which must do nothing. Opt-in: AURAFALL_E2E=1 swift test --filter e2eShortCommands
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eShortCommandsActAtOnce() async throws {
    let locked = Voice.isScreenLocked
    Voice.isScreenLocked = { false }
    defer { Voice.isScreenLocked = locked }
    Agent.sharesScreen = false
    AppSettings.shared.speakReplies = false
    let mac = PretendMac(), session = Session.shared, voice = Voice.shared, command = "check my notes"
    Tools.standIn = { await mac.run($0, $1) }
    Routine.learn(Routine(request: command, steps: [["tool": "open_app", "args": ["name": "Notes"]]], say: "Here they are."))
    session.phase = .idle
    await Dictation.shared.load()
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

@Test func aLoudRequestDoesNotMaskAQuietWakeOrGoodbye() throws {
    let tap = AudioTap(), calls = LiveTexts()
    tap.onVoice = { calls.add("voice") }
    tap.ingest(try sound(0.001))
    tap.ingest(try sound(0.7))
    #expect(calls.all.count == 1)
    _ = tap.takeSamples()
    tap.ingest(try sound(0.001))
    #expect(calls.all.count == 1)
    tap.ingest(try sound(0.012))
    #expect(calls.all.count == 2)
    tap.ingest(try sound(0.7))
    tap.reset(sink: nil)
    tap.ingest(try sound(0.012))
    #expect(calls.all.count == 3)
}

@Test func aLateNameResultCannotDiscardTheNextGreeting() async throws {
    let tap = AudioTap()
    tap.ingest(try sound(0.001))
    tap.ingest(try sound(0.7))
    tap.keepEverything()
    let previous = tap.lastLoud
    try await Task.sleep(for: .seconds(AudioTap.longPause))
    tap.ingest(try sound(0.012))
    let current = tap.lastLoud
    #expect(current > previous)
    let count = tap.samplesSoFar().count
    #expect(!tap.finishName(ifUnchanged: previous))
    #expect(tap.samplesSoFar().count == count)
    for _ in 0..<5 { tap.ingest(try sound(0.001)) }
    #expect(tap.finishName(ifUnchanged: current))
    #expect(tap.samplesSoFar().count == AudioTap.onset)
}

/// Silently: the notes are loud enough, don't crackle and fade out, and macOS plays them away from the main thread.
@Test func listeningSoundsAreShortAndClear() async {
    for notes in [Chime.rising, Chime.falling] {
        let samples = Chime.samples(notes)
        #expect(samples.count == 26_460 && samples.map(abs).max()! > 0.3 && samples.map(abs).max()! < 0.6 && samples.suffix(100).allSatisfy { abs($0) < 0.002 })
    }
    for isListening in [true, false] { #expect(await Chime.shared.play(isListening: isListening, volume: 0)) }
}

/// The microphone hears them too, up to louder than the user.
@Test func itsOwnSoundsAreNobodyTalking() throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, words = try audio([("scroll down", silence: 0)]).samples
    func isTaken(_ sound: [Float], isExpected: Bool = true) throws -> Bool {
        let tap = AudioTap(), calls = LiveTexts()
        tap.ingest(try AurafallTests.sound(0.001))
        tap.onVoice = { calls.add("voice") }
        if isExpected { tap.expectChime() }
        for start in stride(from: 0, to: sound.count - 512, by: 512) {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
            buffer.frameLength = 512
            for i in 0..<512 { buffer.floatChannelData![0][i] = sound[start + i] }
            tap.ingest(buffer)
        }
        return !calls.all.isEmpty
    }
    for notes in [Chime.rising, Chime.falling] {
        let chime = Chime.samples(notes, rate: 24_000)
        #expect(try isTaken(chime, isExpected: false))
        for volume in [0.1, 0.5, 1, 1.8] as [Float] { #expect(try !isTaken(chime.map { $0 * volume }), "\(notes) at \(volume)") }
        #expect(try isTaken(zip(chime, words).map { $0 * 0.5 + $1 }), "words over \(notes)")
    }
}

@Test func theGreetingSetsProximityEvenWhenLoudConversationIsStillBuffered() throws {
    let tap = AudioTap(), calls = LiveTexts()
    tap.ingest(try sound(0.001))
    for _ in 0..<10 { tap.ingest(try sound(0.7)) }
    for _ in 0..<12 { tap.ingest(try sound(0.001)) }
    for _ in 0..<6 { tap.ingest(try sound(0.04)) }
    tap.followOnlyNear(0.2)
    _ = tap.takeSamples()
    tap.onVoice = { calls.add("voice") }
    tap.ingest(try sound(0.006))
    #expect(calls.all.isEmpty)
    tap.ingest(try sound(0.025))
    #expect(calls.all.count == 1)
}

extension SharedAgentTests {
    /// "Hi!" and "Bye!" take the place of the sound, for that one change of the microphone.
    @MainActor @Test func noSoundWhereItSaysSomething() {
        let session = Session.shared, settings = AppSettings.shared, before = (session.playChime, settings.listeningSounds)
        var heard: [Bool] = []
        session.playChime = { heard.append($0) }
        defer { (session.playChime, settings.listeningSounds) = before }
        settings.listeningSounds = true
        session.micOn = true
        session.micOn = false
        #expect(heard == [true, false])
        session.isWordEnough = true
        session.micOn = true
        #expect(heard == [true, false])
        session.micOn = false
        #expect(heard == [true, false, false])
        settings.listeningSounds = false
        session.micOn = true
        session.micOn = false
        #expect(heard.count == 3)
    }
}
