import CoreML
import Foundation

/// Turns speech into 192 numbers that say whose voice it is, however long it is and whatever is being said.
/// Assets/VoiceCheck.mlmodelc is the ReDimNet2+ model with weights rounded to 8 bits; see the README.md next to it. It runs on the Neural Engine, so the processor has almost nothing to do.
struct VoiceModel: @unchecked Sendable {   // Core ML models can be used from several threads at once
    static let size = 192
    /// A model that comes with the app; tests run without the app around them.
    static func file(_ name: String) -> URL {
        Bundle.main.url(forResource: name, withExtension: "mlmodelc") ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Assets/\(name).mlmodelc").standardizedFileURL
    }
    private let model: MLModel

    init() async throws {
        let setup = MLModelConfiguration()
        setup.computeUnits = .cpuAndNeuralEngine
        model = try await MLModel.load(contentsOf: Self.file("VoiceCheck"), configuration: setup)
        _ = try await numbers(of: [0])   // the first run is slow
    }

    /// 16 kHz mono in, a direction out: the more two of them agree, the more alike the voices. The model takes 2 s,
    /// so shorter speech is repeated until it fills them, and longer speech is the average of several stretches.
    func numbers(of speech: [Float]) async throws -> [Float] {
        let length = Int(2 * Dictation.sampleRate), beyond = max(0, speech.count - length), stretches = (speech.count + length - 1) / length
        var sum = [Float](repeating: 0, count: Self.size)
        for i in 0..<stretches {
            let start = stretches > 1 ? beyond * i / (stretches - 1) : 0
            let audio = MLShapedArray(scalars: (0..<length).map { speech[(start + $0) % speech.count] }, shape: [1, length])
            let result = try await model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": MLMultiArray(audio)]))
            guard let voice = result.featureValue(for: "voice")?.multiArrayValue, voice.count == Self.size else { throw ToolError.failed("The voice model gave no answer.") }
            sum = zip(sum, MLShapedArray<Float>(converting: voice).scalars).map(+)
        }
        return Self.unit(sum)
    }

    static func unit(_ v: [Float]) -> [Float] {
        let length = max(1e-9, sqrt(likeness(v, v)))
        return v.map { $0 / length }
    }
    /// 1 is the same voice, 0 has nothing to do with it.
    static func likeness(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }
}
