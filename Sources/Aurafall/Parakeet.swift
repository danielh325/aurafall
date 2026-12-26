import AVFoundation
import FluidAudio

/// Turns a finished recording into text with NVIDIA Parakeet 0.6B (English) on the Neural Engine, so a busy Mac doesn't slow it down.
/// The model (about 465 MB) downloads once; no audio is sent anywhere.
actor Parakeet {
    static let shared = Parakeet()
    static let sampleRate: Double = 16_000
    private static let shortest = Int(sampleRate)   // the model refuses very short recordings, so "stop" is padded to 1 s

    private var model: AsrManager?
    private var loading: Task<AsrManager?, Never>?

    @MainActor private static var folder: URL { Agent.workDir.appendingPathComponent("Speech/parakeet-tdt-0.6b-v2-coreml") }

    /// At launch: the first request is then as quick as later ones. Leaves the download to the first time the microphone is used.
    func loadIfDownloaded() async {
        if AsrModels.modelsExist(at: await Self.folder, version: .v2) { await load() }
    }

    /// Gets the model ready, downloading it the first time. False if that didn't work; the next call tries again.
    @discardableResult
    func load() async -> Bool {
        if model != nil { return true }
        let task = loading ?? Task {
            do {
                let manager = AsrManager(config: .default)
                try await manager.loadModels(try await AsrModels.downloadAndLoad(to: await Self.folder, version: .v2))
                _ = try await Self.text([Float](repeating: 0, count: Self.shortest), manager)   // the first run is slow
                return manager
            } catch {
                NSLog("Aurafall voice: Parakeet unavailable, using Apple's transcript: \(error)")
                return nil
            }
        }
        loading = task
        model = await task.value
        loading = nil
        return model != nil
    }

    /// For someone who is waiting: true as soon as the model is ready, false if it isn't after this many seconds.
    func isLoaded(within seconds: TimeInterval) async -> Bool {
        if model == nil { Task { await load() } }
        let deadline = Date() + seconds
        while model == nil, Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
        return model != nil
    }

    /// 16 kHz mono float samples in, text out. nil means use the fallback transcript, as while the model is still loading.
    func transcribe(_ recording: [Float]) async -> String? {
        guard let model else {
            Task { await load() }
            return nil
        }
        let samples = Self.trimSilence(recording)
        guard !samples.isEmpty else { return nil }
        do {
            let text = try await Self.text(samples + [Float](repeating: 0, count: max(0, Self.shortest - samples.count)), model)
            return text.isEmpty ? nil : HeardNames.correct(text)
        } catch {
            NSLog("Aurafall voice: Parakeet error: \(error)")
            return nil
        }
    }

    private static func text(_ samples: [Float], _ model: AsrManager) async throws -> String {
        var state = try TdtDecoderState()
        return try await model.transcribe(samples, decoderState: &state).text
    }

    /// Only the part with a voice in it: up to 15 s takes one run of the model, longer recordings take more.
    static func trimSilence(_ samples: [Float]) -> [Float] {
        let window = Int(sampleRate / 50), margin = 15   // 20 ms and 0.3 s
        let levels = stride(from: 0, to: samples.count, by: window).map { start in
            samples[start..<min(start + window, samples.count)].reduce(0) { max($0, abs($1)) }
        }
        guard let peak = levels.max(), let first = levels.firstIndex(where: { $0 > peak * 0.05 }), let last = levels.lastIndex(where: { $0 > peak * 0.05 }) else { return samples }
        return Array(samples[max(0, first - margin) * window..<min((last + margin) * window, samples.count)])
    }

    /// Resamples any PCM buffer to 16 kHz mono float32 samples for the model.
    static func resample(_ buffer: AVAudioPCMBuffer) -> [Float] {
        guard let out = convert(buffer, to: AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!),
              let ch = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
    }

    /// One-shot AVAudioConverter; fine per tap buffer since the converter is cheap to make.
    static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0, let converter = AVAudioConverter(from: buffer.format, to: format) else { return nil }
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? out : nil
    }
}
