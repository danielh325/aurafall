import AVFoundation
import FluidAudio

/// Kokoro, a natural-sounding voice that runs on this Mac. The model (about 150 MB) downloads once; no text is sent anywhere.
@MainActor
final class NaturalVoice: ObservableObject {
    static let shared = NaturalVoice()
    enum State: Equatable { case idle, loading, ready, failed }

    nonisolated static let voices = [(id: "af_heart", name: "Heart"), (id: "af_bella", name: "Bella"), (id: "am_michael", name: "Michael")]

    @Published private(set) var state = State.idle
    // The folded generator is beta and adds about 550 MB for a few hundredths of a second.
    private let model = KokoroAneManager(directory: Agent.workDir.appendingPathComponent("Voice"), version: .v3, foldedGenerator: false)

    /// The Kokoro voice for a saved choice; nil means the user picked one of the Mac's own voices.
    nonisolated static func id(chosen: String) -> String? {
        chosen.isEmpty ? voices[0].id : voices.first { $0.id == chosen }?.id
    }

    func load() async {
        guard state == .idle || state == .failed else { return }
        state = .loading
        do {
            try await model.initialize(preloadVoices: Set(Self.voices.map(\.id)), prewarm: .stages)
            state = .ready
        } catch {
            NSLog("Aurafall voice: Kokoro unavailable, using the Mac's voice: \(error)")
            state = .failed
        }
    }

    func synthesize(_ text: String, voice: String) -> AsyncThrowingStream<KokoroAneSynthesisResult, Error> {
        model.synthesizeStreaming(text: text, voice: voice)
    }

    /// Plays each sentence as soon as it is ready and returns once the last has been heard, or at once if cancelled.
    func play(_ text: String, voice: String, volume: Float = 1) async throws {
        var heard = 0
        for _ in 0..<Self.maxOutputs {
            guard let more = try await playOnCurrentOutput(text, voice: voice, volume: volume, skipping: heard) else { return }
            heard += more
            try await Task.sleep(for: Speaker.deviceSettles)
        }
        throw ToolError.failed("the sound output kept changing")
    }
    private static let maxOutputs = 4

    /// Returns nil when all has been heard. If the output changes meanwhile, such as AirPods connecting, returns how many sentences were heard.
    private func playOnCurrentOutput(_ text: String, voice: String, volume: Float, skipping: Int) async throws -> Int? {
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
        defer { player.stop(); engine.stop() }
        player.play()

        var parts = 0, scheduled = 0, heard = 0
        for try await part in synthesize(text, voice: voice) {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(part.samples.count)), !part.samples.isEmpty else { continue }
            parts += 1
            guard parts > skipping else { continue }
            buffer.frameLength = buffer.frameCapacity
            buffer.floatChannelData![0].update(from: part.samples, count: part.samples.count)
            // When the output changes, everything still waiting is reported as played too, but by then the engine has stopped.
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in if engine.isRunning { signal.yield() } }
            scheduled += 1
        }
        guard scheduled > 0 else { return nil }
        for await _ in events { heard += 1; if heard == scheduled { return nil } }
        try Task.checkCancellation()
        return heard
    }
}
