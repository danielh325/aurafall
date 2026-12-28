import AVFoundation

/// How fast it talks. The voice doesn't get higher or lower with it.
enum Tempo {
    nonisolated static let range = 0.5...2.0

    static func label(_ speed: Double) -> String { speed.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US"))) + "×" }

    /// What makes one of the Mac's own voices talk that fast. Its steps are uneven; measured with Tingting and Samantha, and with Eddy, whose kind goes by other ones.
    static func rate(_ speed: Double, for voice: String = "") -> Float {
        let steps = voice.contains(".eloquence.") ? [0.42, 0.49, 0.57, 0.70, 0.82, 1, 1.62, 2.63] : [0.56, 0.67, 0.72, 0.83, 0.91, 1, 1.59, 2.10]   // at 0, 0.1, …
        guard let next = steps.firstIndex(where: { $0 >= speed }), next > 0 else { return speed < 1 ? 0 : 0.7 }
        return Float(Double(next - 1) + (speed - steps[next - 1]) / (steps[next] - steps[next - 1])) / 10
    }

    /// Speeds finished sound up or slows it down. All of a sentence at once, as a seam within one would be heard.
    nonisolated static func change(_ samples: [Float], by speed: Double, rate: Int) throws -> [Float] {
        guard abs(speed - 1) > 0.01, !samples.isEmpty, let sound = ChineseSpeech.buffer(samples, rate: Double(rate)) else { return samples }
        let engine = AVAudioEngine(), player = AVAudioPlayerNode(), stretch = AVAudioUnitTimePitch(), step: AVAudioFrameCount = 4096
        stretch.rate = Float(min(max(speed, range.lowerBound), range.upperBound))
        engine.attach(player)
        engine.attach(stretch)
        engine.connect(player, to: stretch, format: sound.format)
        engine.connect(stretch, to: engine.mainMixerNode, format: sound.format)
        try engine.enableManualRenderingMode(.offline, format: sound.format, maximumFrameCount: step)
        try engine.start()
        defer { player.stop(); engine.stop() }
        player.scheduleBuffer(sound)
        player.play()
        guard let part = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: step) else { return samples }
        let late = Int(stretch.latency * Double(rate)), wanted = Int(Double(samples.count) / Double(stretch.rate))   // it answers a little late
        var out: [Float] = []
        while out.count < wanted + late {
            guard try engine.renderOffline(step, to: part) == .success, part.frameLength > 0 else { break }
            out += UnsafeBufferPointer(start: part.floatChannelData![0], count: Int(part.frameLength))
        }
        return Array(out.dropFirst(late).prefix(wanted))
    }
}
