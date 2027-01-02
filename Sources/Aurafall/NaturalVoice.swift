import AVFoundation
import FluidAudio

/// Kokoro, a natural-sounding voice that runs on this Mac. The model (about 150 MB, and 240 MB for Mandarin) downloads once; no text is sent anywhere.
@MainActor
final class NaturalVoice: ObservableObject {
    static let shared = NaturalVoice(isMandarin: false), mandarin = NaturalVoice(isMandarin: true)
    enum State: Equatable { case idle, loading, ready, failed }

    nonisolated static let voices = [(id: "af_heart", name: "Heart"), (id: "af_bella", name: "Bella"), (id: "am_michael", name: "Michael")]
    nonisolated static let mandarinVoices = [(id: "zf_001", name: "Female"), (id: "zm_010", name: "Male")]

    @Published private(set) var state = State.idle
    // The folded generator is beta and adds about 550 MB for a few hundredths of a second.
    private let model: KokoroAneManager, isMandarin: Bool

    private init(isMandarin: Bool) {
        self.isMandarin = isMandarin
        model = KokoroAneManager(variant: isMandarin ? .mandarin : .english, directory: Agent.workDir.appendingPathComponent("Voice"), version: .v3, foldedGenerator: false)
    }

    /// The Kokoro voice for a saved choice; nil means the user picked one of the Mac's own voices.
    nonisolated static func id(chosen: String) -> String? {
        chosen.isEmpty ? voices[0].id : voices.first { $0.id == chosen }?.id
    }

    /// The same for Mandarin.
    nonisolated static func mandarinID(chosen: String) -> String? {
        chosen.isEmpty ? mandarinVoices[0].id : mandarinVoices.first { $0.id == chosen }?.id
    }

    /// Gets the Mandarin voice for those who speak it, and frees its memory for those who don't any more.
    static func updateMandarin() {
        let settings = AppSettings.shared
        if settings.understandChinese, mandarinID(chosen: settings.mandarinVoiceID) != nil {
            if settings.speakReplies || settings.phoneLink { Task { await mandarin.load() } }
        } else if mandarin.state == .ready {
            mandarin.state = .idle
            Task { await mandarin.model.cleanup() }
        }
    }

    func load() async {
        guard state == .idle || state == .failed else { return }
        state = .loading
        do {
            try await model.initialize(preloadVoices: Set((isMandarin ? Self.mandarinVoices : Self.voices).map(\.id)), prewarm: .stages)
            if isMandarin { _ = try await model.englishPhonemes(for: "Ready") }   // for the names in it
            state = .ready
            if isMandarin { Self.updateMandarin() }   // may have been turned off meanwhile
        } catch {
            NSLog("Aurafall voice: Kokoro\(isMandarin ? " for Mandarin" : "") unavailable, using the Mac's voice: \(error)")
            state = .failed
        }
    }

    /// Whether it can read now. If it couldn't be loaded, such as without internet, that is tried again for the next reply.
    func isReady() -> Bool {
        if state == .failed { if isMandarin { Self.updateMandarin() } else { Task { await load() } } }
        return state == .ready
    }

    /// The sound of each sentence as soon as it is ready. Kokoro could talk faster itself, but from 1.5 on it swallows words.
    func synthesize(_ text: String, voice: String, speed: Double? = nil) -> AsyncThrowingStream<[Float], Error> {
        let parts = sentences(of: text, voice: voice), speed = speed ?? AppSettings.shared.speechSpeed
        return AsyncThrowingStream { sink in
            let work = Task {
                do {
                    for try await part in parts {
                        let sound = Self.withoutLead(part)
                        sink.yield(try await Task.detached { try Tempo.change(sound, by: speed, rate: KokoroAneConstants.sampleRate) }.value)
                    }
                    sink.finish()
                } catch { sink.finish(throwing: error) }
            }
            sink.onTermination = { _ in work.cancel() }
        }
    }

    /// As Kokoro makes them.
    private func sentences(of text: String, voice: String) -> AsyncThrowingStream<[Float], Error> {
        let model = model, isMandarin = isMandarin
        return AsyncThrowingStream { sink in
            let work = Task {
                do {
                    if isMandarin {
                        for piece in MixedText.pieces(of: text) {
                            let sounds = try await MixedText.sounds(of: piece, mandarin: { try await model.phonemes(for: $0) }, english: { try await model.englishPhonemes(for: $0) })
                            try Task.checkCancellation()
                            sink.yield(try await model.synthesizeFromPhonemesDetailed(sounds, voice: voice).samples)
                        }
                    } else {
                        for try await part in model.synthesizeStreaming(text: text, voice: voice) { sink.yield(part.samples) }
                    }
                    sink.finish()
                } catch { sink.finish(throwing: error) }
            }
            sink.onTermination = { _ in work.cancel() }
        }
    }

    /// Kokoro begins every text with up to 0.4 s of silence, for which the user would only wait.
    nonisolated static func withoutLead(_ samples: [Float]) -> [Float] {
        Array(samples.dropFirst(max(0, (samples.firstIndex { abs($0) > audible } ?? 0) - KokoroAneConstants.sampleRate / 30)))
    }
    private nonisolated static let audible: Float = 0.01

    /// Plays each sentence as soon as it is ready and returns once the last has been heard, or at once if cancelled.
    func play(_ script: Script, voice: String, volume: Float = 1) async throws {
        var heard = 0
        for _ in 0..<Self.maxOutputs {
            guard let more = try await playOnCurrentOutput(script, voice: voice, volume: volume, skipping: heard) else { return }
            heard += more
            try await Task.sleep(for: Speaker.deviceSettles)
        }
        throw ToolError.failed("the sound output kept changing")
    }
    private static let maxOutputs = 4

    /// Returns nil when all has been heard. If the output changes meanwhile, such as AirPods connecting, returns how many sentences were heard.
    private func playOnCurrentOutput(_ script: Script, voice: String, volume: Float, skipping: Int) async throws -> Int? {
        // A new engine each time always follows the current output.
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(KokoroAneConstants.sampleRate), channels: 1)!
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = volume
        let (events, signal) = AsyncStream<Void>.makeStream()
        // Changing the output device stops the engine; without this the wait below, and the muted mic, would never end.
        let change = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in signal.finish() }
        defer { NotificationCenter.default.removeObserver(change) }
        try engine.start()
        defer {
            if Self.playing === player { Self.playing = nil }
            player.stop()
            engine.stop()
        }
        Self.tellTalkOver(what: engine)
        player.play()
        Self.playing = player
        let heard = Heard(), counting = Task { await heard.follow(events) { engine.isRunning } }
        defer { counting.cancel() }

        var texts = 0, parts = 0, scheduled = 0, seconds = 0.0
        while let text = await script.part(texts) {
            try Task.checkCancellation()
            guard engine.isRunning else { return heard.count }
            texts += 1
            for try await sound in script.isBrief ? synthesize(text, voice: voice, speed: 1) : synthesize(text, voice: voice) {
                let part = script.isBrief ? Array(Self.withoutLead(sound.reversed()).reversed()) : sound
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(part.count)), !part.isEmpty else { continue }
                parts += 1
                guard parts > skipping else { continue }
                buffer.frameLength = buffer.frameCapacity
                buffer.floatChannelData![0].update(from: part, count: part.count)
                // Asking the engine anything in here would freeze the app when the reply is stopped: `player.stop()` waits for this, and this for the engine.
                player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in signal.yield() }
                script.soundBegins()
                (scheduled, seconds) = (scheduled + 1, seconds + Double(part.count) / format.sampleRate)
            }
        }
        guard heard.count < scheduled else { return nil }
        heard.total = scheduled
        // macOS's sound service can get stuck, and until the end nobody would be listened to.
        let limit = Task { try await Task.sleep(for: .seconds(seconds + 20)); signal.finish() }
        defer { limit.cancel() }
        await withTaskCancellationHandler { await counting.value } onCancel: { signal.finish() }
        try Task.checkCancellation()
        if heard.count == scheduled { return nil }
        guard !engine.isRunning else { throw ToolError.failed("nothing was played") }
        return heard.count
    }

    private static weak var playing: AVAudioPlayerNode?

    /// Pause queued audio immediately, even when synthesis is still working on
    /// the next sentence. A late decision cannot start a replacement player.
    static func pauseForSpeech() -> (() -> Void)? {
        guard let player = playing, player.isPlaying else { return nil }
        player.pause()
        return { [weak player] in
            guard let player, playing === player, player.engine?.isRunning == true else { return }
            player.play()
        }
    }

    /// Whoever listens has to tell this from the user's words.
    private static func tellTalkOver(what engine: AVAudioEngine) {
        let talkOver = Voice.shared.tap.talkOver
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, when in
            guard when.isHostTimeValid else { return }
            talkOver.playing(Dictation.resample(buffer), at: AVAudioTime.seconds(forHostTime: when.hostTime))
        }
    }

    /// How many sentences have been heard. Counted from the start, as the output can change while the rest is still being made.
    @MainActor final class Heard {
        private(set) var count = 0
        /// Known once all of them are made.
        var total: Int?

        func follow(_ played: AsyncStream<Void>, while isRunning: () -> Bool) async {
            for await _ in played {
                guard isRunning() else { return }   // when the output changes, everything still waiting is reported as played too, but by then the engine has stopped
                count += 1
                if count == total { return }
            }
        }
    }
}
