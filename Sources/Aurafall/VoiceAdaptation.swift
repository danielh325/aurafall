import Foundation

/// One running mean per input. No recordings, individual utterances or transcripts.
struct VoiceAdaptation: Codable {
    struct Mean: Codable {
        var vector: [Float]
        var count: Int

        var valid: Bool {
            (1...1_000_000_000).contains(count) && vector.count == VoiceModel.size &&
                (0.01...1.01).contains(VoiceModel.likeness(vector, vector))
        }

        mutating func include(_ voice: [Float]) {
            count = min(count + 1, 1_000_000_000)
            // Gradually forget older observations without keeping a history of them.
            let rate = 1 / Float(min(count, 32))
            vector = zip(vector, voice).map { $0 + rate * ($1 - $0) }
        }
    }

    var inputs: [String: Mean] = [:]
    var count: Int { inputs.values.reduce(0) { $0 + $1.count } }
    static func phone(_ id: UUID) -> String { "phone/" + id.uuidString }
    static func read(_ file: URL) -> Self {
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Self.self, from: data),
              saved.inputs.values.allSatisfy(\.valid) else { return Self() }
        return saved
    }
}

extension VoiceCheck {
    struct Observation {
        let vector: [Float], input: String, generation: UUID
    }

    private var input: String? {
        if let phone = Self.phone { return phone.id.map(VoiceAdaptation.phone) }
        return microphone.map { "mac/" + $0 }
    }

    /// Only the original enrollment can authorize learning. Even a successful
    /// adaptive match cannot teach itself or alter the unlock fingerprint.
    func observation(_ parts: [(voice: [Float], count: Int)]) -> Observation? {
        guard isOn, AppSettings.shared.learnFromRequests, let input,
              parts.reduce(0, { $0 + $1.count }) >= Int(2 * Dictation.sampleRate) else { return nil }
        var sum = [Float](repeating: 0, count: VoiceModel.size)
        for (v, samples) in parts {
            guard samples > 0, v.count == VoiceModel.size, (0.99...1.01).contains(VoiceModel.likeness(v, v)) else { return nil }
            let score = likeness(v)
            guard score >= 0.35, guests.allSatisfy({ likeness(v, to: $0) + 0.12 < score }) else { return nil }
            sum = zip(sum, v).map { $0 + Float(samples) * $1 }
        }
        let vector = VoiceModel.unit(sum)
        guard likeness(vector) >= 0.50 else { return nil }
        return Observation(vector: vector, input: input, generation: generation)
    }

    /// Only the final accepted request may commit, never a preview or wake check.
    func accept(_ observation: Observation?) {
        guard let observation, observation.generation == generation, observation.input == input,
              isOn, AppSettings.shared.learnFromRequests else { return }
        var next = adaptation
        if var mean = next.inputs[observation.input] {
            mean.include(observation.vector)
            next.inputs[observation.input] = mean
        } else {
            next.inputs[observation.input] = .init(vector: observation.vector, count: 1)
        }
        persist(next)
    }

    /// Confine adaptation to ordinary requests. The training, wake and unlock
    /// paths still call verdict/likeness directly with their original thresholds.
    func requestVerdict(on voice: [Float], lasting seconds: Double, of guest: String?) -> Verdict {
        let original = verdict(on: voice, lasting: seconds, of: guest)
        guard guest == nil, original == .unsure, isOn, AppSettings.shared.learnFromRequests,
              let input, let mean = adaptation.inputs[input], mean.count >= 3 else { return original }
        let base = likeness(voice), needed = Self.needed(for: seconds)
        guard base >= needed - 0.04, guests.allSatisfy({ likeness(voice, to: $0) + 0.12 < base }) else { return original }
        let recent = VoiceModel.likeness(VoiceModel.unit(mean.vector), voice)
        // Blending alone let similar speakers through. Require the recent mean
        // to clear the ordinary cutoff independently by a full tenth.
        return recent >= needed + 0.10 ? .owner : original
    }

    func forgetAdaptation(on phone: UUID? = nil) {
        generation = UUID()
        var next = adaptation
        if let phone { next.inputs[VoiceAdaptation.phone(phone)] = nil } else { next.inputs.removeAll() }
        persist(next)
    }

    private func persist(_ next: VoiceAdaptation) {
        do {
            if next.inputs.isEmpty {
                if FileManager.default.fileExists(atPath: adaptationFile.path) { try FileManager.default.removeItem(at: adaptationFile) }
            } else {
                try JSONEncoder().encode(next).write(to: adaptationFile, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: adaptationFile.path)
            }
            adaptation = next
            adaptationError = false
        } catch {
            adaptationError = true
            NSLog("Aurafall could not update voice learning.")
        }
    }
}
