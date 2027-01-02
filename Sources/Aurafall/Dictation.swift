import AVFoundation
import FluidAudio

/// Turns a finished recording into text with Cohere Transcribe 2.0 Nano (English) on the Neural Engine, so a busy Mac doesn't slow it down.
/// It also makes sense of mumbling, whispering and single words. The model (about 450 MB) downloads once; no audio is sent anywhere.
actor Dictation {
    static let shared = Dictation()
    static let sampleRate: Double = 16_000

    private var model: CoherePipeline.LoadedModels?
    private var loading: Task<CoherePipeline.LoadedModels?, Never>?
    private let pipeline = CoherePipeline()

    private static let repo = Repo.cohereTranscribe2NanoCoreml
    @MainActor private static var downloads: URL { Agent.workDir.appendingPathComponent("Speech") }
    @MainActor private static var folder: URL { downloads.appendingPathComponent(repo.folderName) }

    /// At launch: the first request is then as quick as later ones. Leaves the download to the first time the microphone is used.
    func loadIfDownloaded() async {
        guard FileManager.default.fileExists(atPath: await Self.folder.appendingPathComponent("vocab.json").path), await load() else { return }   // the last file to arrive
        try? FileManager.default.removeItem(at: await Self.downloads.appendingPathComponent("parakeet-tdt-0.6b-v2"))   // the model used before, as large as this one
    }

    /// Gets the model ready, downloading it the first time. False if that didn't work; the next call tries again.
    @discardableResult
    func load() async -> Bool {
        if model != nil { return true }
        let task = loading ?? Task {
            do {
                let model: CoherePipeline.LoadedModels
                do { model = try await Self.model(in: Self.folder) } catch {
                    try await ModelHub.download(Self.repo, to: Self.downloads, variant: "base")
                    model = try await Self.model(in: Self.folder)
                }
                _ = try await pipeline.transcribe(audio: [Float](repeating: 0, count: Int(Self.sampleRate)), models: model)   // the first run is slow
                return model
            } catch {
                NSLog("Aurafall voice: speech model unavailable, using Apple's transcript: \(error)")
                return nil
            }
        }
        loading = task
        model = await task.value
        loading = nil
        return model != nil
    }

    private static func model(in folder: URL) async throws -> CoherePipeline.LoadedModels {
        try await CoherePipeline.loadModels(encoderDir: folder, decoderDir: folder, vocabDir: folder, model: .transcribe2Nano, wordTimestamps: false)
    }

    /// For someone who is waiting: true as soon as the model is ready, false if it isn't after this many seconds.
    func isLoaded(within seconds: TimeInterval) async -> Bool {
        if model == nil { Task { await load() } }
        let deadline = Date() + seconds
        while model == nil, Date() < deadline, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        return model != nil
    }

    /// 16 kHz mono float samples in, text out. nil means use the fallback transcript, as while the model is still loading.
    func transcribe(_ recording: [Float], reuse: CohereWindowReuseContext? = nil) async -> String? {
        guard let model else {
            Task { await load() }
            return nil
        }
        guard !recording.isEmpty else { return nil }
        do {
            // Rarely, it writes the same letters over and over. Nobody says that much in the time.
            // The budget applies to a single window, even in a long recording. Keep it
            // stable as the tail grows so FluidAudio can reuse exact earlier windows.
            let duration = Double(recording.count) / Self.sampleRate
            let window = Double(CohereAsrConfig.maxAudioSeconds)
            let most = 20 + Int(min(duration, window) * Self.mostTokensPerSecond)
            let result = try await pipeline.transcribeLong(
                audio: recording, models: model, maxNewTokens: most, chunking: .pauseAligned(),
                reuse: duration > window ? reuse : nil)
            // Of a noise it sometimes only writes a full stop.
            return !result.text.contains { $0.isLetter || $0.isNumber } || result.cappedWindows > 0 ? nil : HeardNames.correct(result.text)
        } catch is CancellationError {
            return nil
        } catch {
            NSLog("Aurafall voice: transcription failed: \(error)")
            return nil
        }
    }
    private static let mostTokensPerSecond = 12.0

    private static let resampleFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!

    /// Resamples any PCM buffer to 16 kHz mono float32 samples for the model.
    static func resample(_ buffer: AVAudioPCMBuffer) -> [Float] {
        guard let out = convert(buffer, to: resampleFormat),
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
