import AVFoundation

/// Chinese replies as sound, all in one of the Mac's own voices: Kokoro's Mandarin voices garble English names ("GitHub" comes out as "yi tu").
enum ChineseVoice {
    static let rate = 24_000

    /// What reads Chinese replies for a phone, or nil if no Chinese voice is installed: then the phone does.
    static func reader() -> ((String) async throws -> [Float])? { macVoice.map { voice in { try await render($0, voice) } } }

    /// Tingting, which comes with macOS, else the best Mandarin voice installed.
    static let macVoice = AVSpeechSynthesisVoice.speechVoices()
        .filter { $0.language == "zh-CN" && !$0.voiceTraits.contains(.isNoveltyVoice) && AVSpeechSynthesisVoice(identifier: $0.identifier) != nil }
        .max { rank($0) < rank($1) }
    private static func rank(_ voice: AVSpeechSynthesisVoice) -> Int { voice.quality.rawValue + (voice.identifier.contains("Tingting") ? 10 : 0) }

    private static let patience: Duration = .seconds(30)

    @MainActor static func render(_ text: String, _ voice: AVSpeechSynthesisVoice) async throws -> [Float] {
        let synthesizer = AVSpeechSynthesizer(), utterance = AVSpeechUtterance(string: text), (parts, part) = AsyncStream.makeStream(of: AVAudioPCMBuffer?.self)
        utterance.voice = voice
        synthesizer.write(utterance) { buffer in
            guard let buffer = buffer as? AVAudioPCMBuffer, buffer.frameLength > 0 else { part.yield(nil); return part.finish() }   // an empty one is the last
            part.yield(buffer)
        }
        let limit = Task { try await Task.sleep(for: patience); part.finish() }
        defer { limit.cancel(); synthesizer.stopSpeaking(at: .immediate) }
        var samples: [Float] = [], voiceRate = 0.0, isWhole = false
        for await buffer in parts {
            guard let buffer else { isWhole = true; break }
            let plain = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1)!
            guard let sound = Dictation.convert(buffer, to: plain), let channel = sound.floatChannelData else { continue }
            voiceRate = plain.sampleRate
            samples += UnsafeBufferPointer(start: channel[0], count: Int(sound.frameLength))
        }
        // All at once: changing the rate piece by piece would click at every seam.
        guard isWhole, let all = ChineseSpeech.buffer(samples, rate: voiceRate), let out = Dictation.convert(all, to: AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!),
              let channel = out.floatChannelData else { throw ToolError.failed("the Mac's Chinese voice said nothing") }
        return Array(UnsafeBufferPointer(start: channel[0], count: Int(out.frameLength)))
    }
}
