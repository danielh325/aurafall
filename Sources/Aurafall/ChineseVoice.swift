import AVFoundation

/// Chinese replies in one of the Mac's own voices: if the user chose one, and until `NaturalVoice.mandarin` is there.
enum ChineseVoice {
    static let rate = 24_000

    /// What reads Chinese replies for a phone, or nil if no Chinese voice is installed: then the phone does.
    @MainActor static func reader() -> ((String) async throws -> [Float])? { reader(macVoice) }
    private static func reader(_ voice: AVSpeechSynthesisVoice?) -> ((String) async throws -> [Float])? { voice.map { voice in { try await render($0, voice) } } }

    /// The phone has its own speech engine. If the Mac voice stalls, stop
    /// trying it for a minute so follow-up replies can play immediately.
    @MainActor private static var retryAfter: ContinuousClock.Instant?
    @MainActor static func phoneReader() -> ((String) async throws -> [Float])? {
        if let retryAfter, retryAfter > .now { return nil }
        guard let read = reader() else { return nil }
        return { text in
            do {
                return try await boundedRead(text, timeout: .milliseconds(2500), read: read)
            } catch {
                if !Task.isCancelled { retryAfter = .now + .seconds(60) }
                throw error
            }
        }
    }

    @MainActor static func boundedRead(_ text: String, timeout: Duration, read: @escaping (String) async throws -> [Float]) async throws -> [Float] {
        let (results, sink) = AsyncThrowingStream<[Float], Error>.makeStream()
        let work = Task {
            do { sink.yield(try await read(text)); sink.finish() }
            catch { sink.finish(throwing: error) }
        }
        let timer = Task {
            try await Task.sleep(for: timeout)
            sink.finish(throwing: ToolError.failed("Use the phone voice"))
        }
        defer { work.cancel(); timer.cancel(); sink.finish() }
        return try await withTaskCancellationHandler {
            for try await samples in results { return samples }
            throw CancellationError()
        } onCancel: {
            sink.finish(throwing: CancellationError())
        }
    }

    /// The one chosen in Settings. Otherwise, or once that is gone from this Mac, or while the natural one isn't ready: Tingting, which comes with macOS, else the best Mandarin voice installed.
    @MainActor static var macVoice: AVSpeechSynthesisVoice? {
        let id = AppSettings.shared.mandarinVoiceID
        return (id.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: id)) ?? standard
    }
    @MainActor private static var standard: AVSpeechSynthesisVoice? {
        _ = watch
        let voices = known ?? voices()
        known = voices
        return voices.first
    }
    /// Listing them takes a tenth of a second, so that is only done again once the Mac's voices change.
    @MainActor static var known: [AVSpeechSynthesisVoice]?
    @MainActor private static let watch = NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { known = nil }
    }

    /// Mandarin voices apps may use, the standard one first. Those from Taiwan only if they don't just repeat one from the mainland.
    static func voices() -> [AVSpeechSynthesisVoice] {
        let all = AVSpeechSynthesisVoice.speechVoices().filter { ["zh-CN", "zh-TW"].contains($0.language) && !$0.voiceTraits.contains(.isNoveltyVoice) && AVSpeechSynthesisVoice(identifier: $0.identifier) != nil }
        let mainland = Set(all.filter { $0.language == "zh-CN" }.map(\.name))
        return all.filter { $0.language == "zh-CN" || !mainland.contains($0.name) }.sorted { (rank($0), $1.name) > (rank($1), $0.name) }
    }
    private static func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
        voice.quality.rawValue * 2 + (voice.identifier.contains("Tingting") ? 40 : 0) + (voice.language == "zh-CN" ? 20 : 0) + (voice.identifier.contains(".eloquence.") ? 0 : 1)
    }
    static func label(_ voice: AVSpeechSynthesisVoice) -> String {
        let more = [voice.language == "zh-TW" ? "Taiwan" : nil, voice.quality == .premium ? "premium" : voice.quality == .enhanced ? "enhanced" : nil].compactMap { $0 }
        return voice.name + (more.isEmpty ? "" : " (\(more.joined(separator: ", ")))")
    }
    static let sample = "我给小王回了消息，把会议改到了三点半。GitHub 上有一个新的 pull request。"
    /// Of any choice in Settings.
    static func name(of id: String) -> String {
        if let natural = NaturalVoice.mandarinID(chosen: id) { return NaturalVoice.mandarinVoices.first { $0.id == natural }!.name + " (natural)" }
        return voices().first { $0.identifier == id }.map(label) ?? id
    }

    private static let patience: Duration = .seconds(6), lastPartsTake: Duration = .milliseconds(200)

    /// One for every line, and never let go: macOS can lock up taking one apart, and a new one is slow to make its first sound.
    @MainActor private static let synthesizer = AVSpeechSynthesizer(), end = SpeechEnd()
    /// What it is reading, even after `render` gave up on that. It can't be stopped, and would mix up two lines.
    @MainActor private(set) static var line: AVSpeechUtterance?

    @MainActor static func render(_ text: String, _ voice: AVSpeechSynthesisVoice) async throws -> [Float] {
        guard line == nil else { return try await systemReader(text, voice.name) }
        nonisolated(unsafe) let utterance = AVSpeechUtterance(string: text)   // other threads only compare it
        let (parts, part) = AsyncStream.makeStream(of: AVAudioPCMBuffer?.self)
        utterance.voice = voice
        line = utterance
        let isOver: @Sendable (Duration) -> Void = { wait in
            Task { @MainActor in
                try? await Task.sleep(for: wait)
                if line === utterance { line = nil }
                part.yield(nil)
                part.finish()
            }
        }
        // Some versions of macOS (27.3) never send the empty buffer, and only tell the delegate.
        end.tell = { if $0 === utterance { isOver(lastPartsTake) } }
        synthesizer.delegate = end
        synthesizer.write(utterance) { buffer in
            guard let buffer = buffer as? AVAudioPCMBuffer, buffer.frameLength > 0 else { return isOver(.zero) }   // an empty one is the last
            part.yield(buffer)
        }
        let firstBuffer = Task { try await Task.sleep(for: .milliseconds(500)); part.finish() }
        let limit = Task { try await Task.sleep(for: patience); part.finish() }
        defer { firstBuffer.cancel(); limit.cancel() }
        var samples: [Float] = [], voiceRate = 0.0, isWhole = false
        await withTaskCancellationHandler {
            for await buffer in parts {
                firstBuffer.cancel()
                guard let buffer else { isWhole = true; break }
                let plain = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1)!
                guard let sound = Dictation.convert(buffer, to: plain), let channel = sound.floatChannelData else { continue }
                voiceRate = plain.sampleRate
                samples += UnsafeBufferPointer(start: channel[0], count: Int(sound.frameLength))
            }
        } onCancel: {
            part.finish()
        }
        try Task.checkCancellation()
        if !isWhole || samples.isEmpty { return try await systemReader(text, voice.name) }
        // All at once: changing the rate piece by piece would click at every seam.
        guard isWhole, let all = ChineseSpeech.buffer(samples, rate: voiceRate), let out = Dictation.convert(all, to: AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!),
              let channel = out.floatChannelData else { throw ToolError.failed("the Mac's Chinese voice said nothing") }
        return Array(UnsafeBufferPointer(start: channel[0], count: Int(out.frameLength)))
    }

    /// Some Mac voices are listed but never deliver AVSpeech buffers. Feed text
    /// through stdin, keep the temporary audio private and bound the fallback.
    static func systemReader(_ text: String, _ name: String = "Tingting") async throws -> [Float] {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let url = folder.appendingPathComponent("voice.aiff")
        let process = Process(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", name, "-o", url.path]
        process.standardInput = input
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        try input.fileHandleForWriting.write(contentsOf: Data(text.prefix(800).utf8))
        try input.fileHandleForWriting.close()
        let deadline = ContinuousClock.now + .seconds(12)
        while process.isRunning, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        guard !process.isRunning, process.terminationStatus == 0 else { throw ToolError.failed("Mandarin voice unavailable") }
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0, file.length < 10_000_000,
              let audio = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw ToolError.failed("Empty speech file")
        }
        try file.read(into: audio)
        guard let out = Dictation.convert(audio, to: AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!),
              let samples = out.floatChannelData else { throw ToolError.failed("Cannot resample speech") }
        return Array(UnsafeBufferPointer(start: samples[0], count: Int(out.frameLength)))
    }
}

private final class SpeechEnd: NSObject, AVSpeechSynthesizerDelegate {
    var tell: (AVSpeechUtterance) -> Void = { _ in }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { DispatchQueue.main.async { self.tell(utterance) } }   // `tell` changes there
}
