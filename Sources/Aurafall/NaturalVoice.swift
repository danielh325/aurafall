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
        // A new engine each time always follows the current output, such as AirPods connected a moment ago.
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(KokoroAneConstants.sampleRate), channels: 1)!
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = volume
        try engine.start()
        defer { player.stop(); engine.stop() }
        player.play()

        let (heard, signal) = AsyncStream<Void>.makeStream()
        // Changing the output device stops the engine; without this the wait below, and the muted mic, would never end.
        let change = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in signal.finish() }
        defer { NotificationCenter.default.removeObserver(change) }

        var waiting = 0
        for try await part in synthesize(text, voice: voice) {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(part.samples.count)), !part.samples.isEmpty else { continue }
            buffer.frameLength = buffer.frameCapacity
            buffer.floatChannelData![0].update(from: part.samples, count: part.samples.count)
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in signal.yield() }
            waiting += 1
        }
        guard waiting > 0 else { return }
        for await _ in heard { waiting -= 1; if waiting == 0 { break } }
    }
}
