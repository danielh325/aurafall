import CoreML

/// Hears whether anybody is speaking, however quietly. Going by loudness alone, the mumbled end of a sentence sounds like the pause after it.
/// Assets/SpeechDetector.mlmodelc is Silero VAD; see the README.md next to it. It needs about 0.1 ms for each 32 ms of sound.
nonisolated final class SpeechDetector {
    private static let turn = NSLock()   // all detectors ask the same model, and Core ML allows only one thread at a time
    nonisolated(unsafe) private static let model: MLModel? = {
        let setup = MLModelConfiguration()
        setup.computeUnits = .cpuOnly
        do { return try MLModel(contentsOf: VoiceModel.file("SpeechDetector"), configuration: setup) } catch {
            NSLog("Aurafall voice: no speech detector, so only loudness counts: \(error)")
            return nil
        }
    }()
    private static let step = 512, overlap = 64, enough: Float = 0.3

    private var sound = [Float](repeating: 0, count: overlap)   // what it hasn't heard yet, and the bit before that
    private var readOffset = 0
    private var memory = (hidden: MLShapedArray<Float>(repeating: 0, shape: [1, 128]), cell: MLShapedArray<Float>(repeating: 0, shape: [1, 128]))
    private(set) var hearsVoice = false

    static var works: Bool { model != nil }

    /// Loads it, which takes a tenth of a second the first time.
    static func prepare() { _ = model }

    /// The next bit of 16 kHz mono sound. True if there is a voice anywhere in it.
    @discardableResult
    func hear(_ samples: some Sequence<Float>) -> Bool {
        guard let model = Self.model else { return false }
        sound += samples
        var heard = false
        while sound.count - readOffset >= Self.overlap + Self.step {
            let windowEnd = readOffset + Self.overlap + Self.step
            let next = MLShapedArray(scalars: sound[readOffset..<windowEnd], shape: [1, Self.overlap + Self.step])
            readOffset += Self.step
            do {
                let result = try Self.turn.withLock { try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio_input": MLMultiArray(next), "hidden_state": MLMultiArray(memory.hidden), "cell_state": MLMultiArray(memory.cell)])) }
                guard let voice = result.featureValue(for: "vad_output")?.multiArrayValue, let hidden = result.featureValue(for: "new_hidden_state")?.multiArrayValue, let cell = result.featureValue(for: "new_cell_state")?.multiArrayValue else { continue }
                memory = (MLShapedArray(converting: hidden), MLShapedArray(converting: cell))
                hearsVoice = voice[0].floatValue >= Self.enough
                heard = heard || hearsVoice
            } catch {
                NSLog("Aurafall voice: speech detector prediction failed: \(error)")
                break
            }
        }
        if readOffset >= 4096 {
            sound.removeFirst(readOffset)
            readOffset = 0
        }
        return heard
    }
}
