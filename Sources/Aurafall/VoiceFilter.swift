import CoreML
import Foundation

/// Lets one person's voice through and takes out everybody else's, even while they talk at the same time.
/// Assets/VoiceFilter.mlmodelc and VoiceFilterKey.mlmodelc are VoxLock with weights rounded to 8 bits; see the README.md next to them.
/// The processor needs about 25 ms for each 0.2 s of sound. The graphics chip can't run it, and the Neural Engine takes five times as long.
struct VoiceFilter: @unchecked Sendable {   // Core ML models can be used from several threads at once
    /// What it has to know about a person.
    struct Key: @unchecked Sendable {
        fileprivate let voice: [String: MLMultiArray]
        /// Its memory after it has heard them for a while. With an empty one it can take the first voice it hears for the wrong one.
        fileprivate var memory: [String: MLMultiArray]
    }
    /// How much of somebody's voice a key is made from.
    static let sampleLength = Int(3 * Dictation.sampleRate)
    /// It hears `step` new samples at a time, and a little of what comes after them. Each of its answers covers `window` samples.
    private static let step = 3200, hop = 128, window = 512, overlap = window - hop, lead = 256
    private let model: MLModel, keyModel: MLModel

    init() async throws {
        let setup = MLModelConfiguration()
        setup.computeUnits = .cpuOnly
        async let filter = MLModel.load(contentsOf: VoiceModel.file("VoiceFilter"), configuration: setup)
        async let key = MLModel.load(contentsOf: VoiceModel.file("VoiceFilterKey"), configuration: setup)
        (model, keyModel) = try await (filter, key)
    }

    /// `sample`: `sampleLength` samples of the person talking.
    func key(for sample: [Float]) throws -> Key {
        let heard = try keyModel.prediction(from: MLDictionaryFeatureProvider(dictionary: ["sample": Self.array(sample, [1, Self.sampleLength])]))
        let empty = MLShapedArray<Float>(repeating: 0, shape: [6, 32, 256])
        let new = Key(voice: try Self.values(["spectrum", "keys", "values"], of: heard), memory: ["hidden": MLMultiArray(empty), "cell": MLMultiArray(empty)])
        return Key(voice: new.voice, memory: try hear(sample, 0..<Self.sampleLength / Self.step, new.memory, new).memory)
    }

    /// Works on these steps of a recording, one after the other. Beyond its ends there is silence.
    /// `offset`: where in the steps the recording begins.
    private func hear(_ recording: [Float], at offset: Int = 0, _ steps: Range<Int>, _ memory: [String: MLMultiArray], _ key: Key) throws -> (frames: [Float], memory: [String: MLMultiArray]) {
        var frames: [Float] = [], memory = memory
        for index in steps {
            let sound = (0..<Self.step + Self.overlap).map { i in
                let at = index * Self.step + i - Self.lead - offset
                return recording.indices.contains(at) ? recording[at] : 0
            }
            let input = key.voice.merging(memory) { $1 }.merging(["sound": Self.array(sound, [1, sound.count])]) { $1 }
            let out = try Self.values(["frames", "newHidden", "newCell"], of: try model.prediction(from: MLDictionaryFeatureProvider(dictionary: input)))
            frames += MLShapedArray<Float>(converting: out["frames"]!).scalars
            memory = ["hidden": out["newHidden"]!, "cell": out["newCell"]!]
        }
        return (frames, memory)
    }

    private static func array(_ values: [Float], _ shape: [Int]) -> MLMultiArray { MLMultiArray(MLShapedArray(scalars: values, shape: shape)) }
    private static func values(_ names: [String], of result: MLFeatureProvider) throws -> [String: MLMultiArray] {
        try Dictionary(uniqueKeysWithValues: names.map { name in
            guard let value = result.featureValue(for: name)?.multiArrayValue else { throw ToolError.failed("The voice filter gave no answer.") }
            return (name, value)
        })
    }

    /// One person's voice in a recording that goes on growing. To be asked by one task at a time.
    actor Stream {
        private let filter: VoiceFilter, key: Key
        private var memory: [String: MLMultiArray]
        private var clean: [Float] = [], open = [Float](repeating: 0, count: overlap)   // finished, and the end that the next answers still add to
        private var steps = 0, base = 0   // `base`: where the first step begins
        /// Far behind, it works on this many parts at once, each of a second or more.
        private static let atOnce = 4, partSteps = 5

        init(_ filter: VoiceFilter, _ key: Key) { (self.filter, self.key, memory) = (filter, key, key.memory) }

        /// The whole recording so far in, as much of that person's voice out. It only has to work on what is new.
        /// `start`: where in all that was heard the recording begins, if its beginning gets forgotten as it goes on.
        func hear(_ recording: [Float], from start: Int = 0) async throws -> [Float] {
            if start < base || start > max(base, base + steps * step - lead) {   // something in between is missing
                (clean, open, memory, steps, base) = ([], [Float](repeating: 0, count: overlap), key.memory, 0, start)
            }
            let old = min(steps, (start - base) / step)
            if old > 0 { (clean, steps, base) = (Array(clean.dropFirst(old * step)), steps - old, base + old * step) }
            let offset = start - base, end = offset + recording.count + lead, ready = max(steps, (end - overlap) / step)
            let parts = min(Self.atOnce, max(1, (ready - steps) / Self.partSteps)), first = steps, count = ready - steps
            let heard = try await withThrowingTaskGroup(of: (Int, [Float], [String: MLMultiArray]).self) { [filter, key, memory] group in
                for part in 0..<parts {
                    group.addTask {
                        // All but the first begin with the memory the key came with.
                        let part = (part, try filter.hear(recording, at: offset, first + count * part / parts..<first + count * (part + 1) / parts, part == 0 ? memory : key.memory, key))
                        return (part.0, part.1.frames, part.1.memory)
                    }
                }
                return try await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }
            }
            let new = Self.join(heard.flatMap(\.1), after: open)
            (clean, open, memory, steps) = (clean + new.done, new.open, heard.last!.2, ready)
            // The rest counts as if silence came after it, until there is more.
            let rest = try filter.hear(recording, at: offset, steps..<(end + step - 1) / step, memory, key)
            return Array((clean + Self.join(rest.frames, after: open).done)[(lead + offset)..<end])
        }

        /// Each sample is the sum of four answers that overlap. `done`: those that have all four.
        private static func join(_ frames: [Float], after open: [Float]) -> (done: [Float], open: [Float]) {
            var sum = open + [Float](repeating: 0, count: frames.count / window * hop)
            for i in frames.indices { sum[i / window * hop + i % window] += frames[i] / -3 }
            return (Array(sum.dropLast(overlap)), Array(sum.suffix(overlap)))
        }
    }
}
