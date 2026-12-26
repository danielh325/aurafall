import CoreML
import FluidAudio
import SwiftUI

/// "Only my voice": tells the owner from other people in the room, so their requests are ignored.
/// It is not a lock. A recording or an AI copy of the owner's voice sounds the same to it, and so do some people.
/// Uses the CAM++ model (about 29 MB), which downloads once when the feature is turned on. No audio is kept or sent anywhere.
@MainActor
final class VoiceCheck: ObservableObject {
    static var shared = VoiceCheck(folder: Agent.workDir)   // tests use one with a folder of its own

    /// `tooShort`: not enough to tell, so it counts as fine. `off`: not turned on, no voice recorded yet, or the model isn't there.
    enum Verdict { case owner, someoneElse, tooShort, off }
    enum State { case idle, loading, ready, failed }
    /// How the owner sounds through one microphone: 192 numbers, averaged over a few sentences.
    struct Profile: Codable, Equatable { let microphone: String, numbers: [Float] }

    @Published private(set) var state = State.idle
    @Published private(set) var profiles: [Profile]
    private let folder: URL
    private var file: URL { folder.appendingPathComponent("My voice/profiles.json") }
    private(set) var model: CampPlusEmbedder?
    private var loading: Task<CampPlusEmbedder, Error>?
    var recent: (numbers: [Float], at: Date)?   // what the owner surely said last
    private var isClose = false, turnedAwayAt = Date.distantPast

    init(folder: URL) {
        (self.folder, profiles) = (folder, [])
        guard let saved = try? Data(contentsOf: file) else { return }
        do { profiles = try JSONDecoder().decode([Profile].self, from: saved).filter { $0.numbers.count == CampPlusEmbedder.embeddingDim && $0.numbers.allSatisfy(\.isFinite) } } catch {
            NSLog("Aurafall voice check: can't read the saved voice: \(error)")
        }
    }

    var isOn: Bool { AppSettings.shared.onlyMyVoice && !profiles.isEmpty }

    // MARK: The model

    /// Gets the model ready, downloading it the first time. False if that didn't work; the next call tries again.
    @discardableResult
    func load() async -> Bool {
        if model != nil { return true }
        let models = folder.appendingPathComponent("Speech")
        let task = loading ?? Task {
            do { return try await Self.open(models) } catch {
                try await ModelHub.download(.campPlus, to: models)
                return try await Self.open(models)
            }
        }
        let failedBefore = state == .failed
        (loading, state) = (task, .loading)
        do { (model, state) = (try await task.value, .ready) } catch {
            NSLog("Aurafall voice check: model unavailable: \(error)")
            if isOn, !failedBefore { Session.shared.reply = "Couldn't get ready to recognize your voice, so I'm listening to everyone for now. You can try again in Settings › My voice." }
            state = .failed
        }
        loading = nil
        return model != nil
    }

    /// Only the CPU: the GPU prepares anew for every length of recording, 130 ms instead of 10.
    private nonisolated static func open(_ models: URL) async throws -> CampPlusEmbedder {
        let cpu = MLModelConfiguration(), folder = models.appendingPathComponent(Repo.campPlus.folderName)
        cpu.computeUnits = .cpuOnly
        let embedder = CampPlusEmbedder(models: CampPlusModels(
            preprocessor: try MLModel(contentsOf: folder.appendingPathComponent(ModelNames.CampPlus.preprocessorFile), configuration: cpu),
            model: try MLModel(contentsOf: folder.appendingPathComponent(ModelNames.CampPlus.modelFile), configuration: cpu)))
        _ = try await embedder.embed(audio: [Float](repeating: 0, count: Int(Parakeet.sampleRate)))   // the first run is slow
        return embedder
    }

    // MARK: Whose voice is it?

    /// Who says this (16 kHz mono)? `.someoneElse` only if it clearly isn't the owner.
    func verdict(_ samples: [Float]) async -> Verdict { isOn ? await judge(samples) : .off }

    /// The same, also while the feature is turned off.
    func judge(_ samples: [Float]) async -> Verdict {
        guard let model else {
            Task { await load() }
            return .off
        }
        let speech = await Self.speech(in: samples), seconds = Double(speech.count) / Parakeet.sampleRate
        guard seconds >= Self.shortest else { return .tooShort }
        let heard: [Float]
        do { heard = try await Self.numbers(of: speech, model) } catch {
            NSLog("Aurafall voice check: \(error)")
            return .off
        }
        return verdict(on: heard, lasting: seconds)
    }

    func verdict(on heard: [Float], lasting seconds: Double) -> Verdict {
        let scores = profiles.map { CampPlusEmbedder.cosine($0.numbers, heard) - handicap(of: $0) }
        guard let own = scores.max(), let best = scores.firstIndex(of: own) else { return .off }
        var score = own, needed = Self.needed(for: seconds)
        // A second says little by itself, but more next to what the owner said just before.
        if seconds < Self.enough, let recent, Date().timeIntervalSince(recent.at) < Self.recently {
            (score, needed) = ((own + CampPlusEmbedder.cosine(recent.numbers, heard) - handicap(of: profiles[best])) / 2, needed + 0.1)
        }
        if own >= Self.sure { recent = (heard, Date()) }
        if score >= Self.sure { return .owner }
        isClose = score >= needed - 0.1
        return score < needed ? .someoneElse : seconds >= Self.enough ? .owner : .tooShort
    }

    /// Through a headset strangers sound more alike too. How different the owner sounds through it than through the first microphone shows by how much.
    private func handicap(of profile: Profile) -> Float {
        let likeness = CampPlusEmbedder.cosine(profile.numbers, profiles[0].numbers)
        return 0.35 * (1 - likeness * likeness)
    }

    /// Chosen on 40 people reading aloud (LibriSpeech dev-clean) so that 2.5% of what the owner says falls below, with noise,
    /// echo and others talking. Measured on other people by `e2eTellsRealPeopleApart`.
    nonisolated static func needed(for seconds: Double) -> Float {
        let points: [(seconds: Double, score: Float)] = [(0.5, -0.04), (1, 0.10), (2, 0.20), (4, 0.24)]
        guard let next = points.firstIndex(where: { $0.seconds > seconds }) else { return points.last!.score }
        guard next > 0 else { return points[0].score }
        let (a, b) = (points[next - 1], points[next])
        return a.score + (b.score - a.score) * Float((seconds - a.seconds) / (b.seconds - a.seconds))
    }
    private nonisolated static let shortest = 0.5, enough = 2.0, longest = 10.0
    /// Only one in twenty strangers of the same sex gets this close with two seconds.
    private nonisolated static let sure: Float = 0.35
    private static let recently: TimeInterval = 60

    /// The moments with a voice in them, the last 10 s of those: silence says nothing about who it is.
    nonisolated static func speech(in samples: [Float]) async -> [Float] {
        let levels = AudioTap.levels(samples), loud = max(0.002, (levels.max() ?? 0) * 0.1), margin = 5
        let voiced = levels.indices.filter { i in levels[max(0, i - margin)...min(levels.count - 1, i + margin)].contains { $0 > loud } }
        return voiced.suffix(Int(longest * Parakeet.sampleRate) / AudioTap.frame).flatMap { samples[$0 * AudioTap.frame..<($0 + 1) * AudioTap.frame] }
    }

    /// The voice as a direction, without what all voices share and what a narrow microphone adds; that makes strangers look alike.
    nonisolated static func numbers(of speech: [Float], _ model: CampPlusEmbedder) async throws -> [Float] {
        let centred = zip(try await model.embed(audio: speech), allVoices).map { $0 - $1 }
        let narrow = CampPlusEmbedder.cosine(centred, narrowMicrophone)
        return unit(zip(centred, narrowMicrophone).map { $0 - narrow * $1 })
    }
    private nonisolated static func unit(_ v: [Float]) -> [Float] {
        let length = max(1e-9, sqrt(CampPlusEmbedder.cosine(v, v)))
        return v.map { $0 / length }
    }
    private nonisolated static let allVoices = Array(constants.prefix(CampPlusEmbedder.embeddingDim)), narrowMicrophone = Array(constants.suffix(CampPlusEmbedder.embeddingDim))
    /// 2 × 192 half-precision numbers: the average voice, and the main difference between the same sentences recorded clean, noisy, with echo and with only
    /// the lower 4 kHz. From 20 of the speakers of LibriSpeech dev-clean (CC BY 4.0, openslr.org/12).
    private nonisolated static let constants: [Float] = Data(base64Encoded: "R6g+JdMrJKQDJI6nIKqAGTQjpCyypEmlFiTDrfcqKqhZLYSdtCbOpg0cBiKPpGys1agEHiKkuiq3q5Yomahhq6So5SXBpy2tgKmgqFCm6RrHJX+op6oqJ4Cf4yc8LWGoFSCyKRieeKzWKRIiGyQkpdsoqqigqaGhj6ckoS2o+6Y0q0MsDqXqp8Cn7SgTKG0o0xTIIjisbaJUqDGp2yxTLCkq2qXzI/gky6Dypc4sJawFrSupI6BpLcmgzCheHkisXSAWJbolUqBnLC6o5SRTHlqkfKwRJSgsSioKLDOgzyjarMusvCkeLUSfDKykqMgtRidlpGckXaMhrNMnR6tVqgWpSKplqNSn7KCAK22s0inJKwqtzSYNpjQpHSi+qC+kfSQYJ2efUSyOGteqlKjoqrErfCsnqeybq6b6rHwlaqxUpKMdJKmuqiMr5SxapUyrbKojpRwdUSNzKcuftpnpLPuoe6vWJWMZ46lnptikWi31h1Urs6ldIOijJxuyJNUgUC3FGiEuTS/FLnKpE6HaKHSsrKtBqxAsJDADosYshSYjo6Irj6lYKiEo/hlMqFedUyxGLeQmTqrrLbYuea+Oq4ipWat9p7OrMZ1uKj0tQibjsImqdq68rkCo7qkTpzGonKzcJNaf1rDvqWMqNyy0qhIcxq7eKiCpiajXIjiokytnMGQlmSlLKDAuwSLuqjyo8RyzKamioCURKhKwfJ2sMOqZn6fSKgqrfzDCqy6iZrAbqSsj7K7/plarDbCGGzmvWa25onCkOqrYse+jXyIqIXAm/q0RpKCloK6lrs6sbS0hp38lPSSLLaqu0KC+q9Qp46pAsNspQywZqwoUBCwlrpEQ2DHQsVIvr60bquCqOKrrr4WsL6quqWWw/ycYp7+i+q5FLMwvUybWKHorqKlaqoipKjC3KlkqTCcaIV+hIC4HIxMomxDoox+unaP0KAcwaDH2JZSqCK6qqC4pwSm1KaCny6m6rn0uqam+pgcriicNpEWtsqfGL3uydqtTITKq")!
        .withUnsafeBytes { $0.bindMemory(to: UInt16.self).map { Float(Float16(bitPattern: UInt16(littleEndian: $0))) } }

    // MARK: Turned away

    /// Someone was ignored. Says so if it may have been the owner after all: it was close, or the second time in a row.
    /// `quietly`: the bar isn't there yet, and shouldn't come up for just anybody.
    func turnedAway(quietly: Bool = false) {
        let session = Session.shared, shown = session.visibleReply ?? "", isAgain = Date().timeIntervalSince(turnedAwayAt) < 30
        turnedAwayAt = Date()
        guard isAgain || isClose && !quietly else { return }
        BarController.shared.reveal()
        if !shown.hasPrefix(Self.unsure) { session.reply = Self.unsure + (shown.isEmpty ? "" : "\n\n" + shown) }   // an answer or a question still on screen stays below
    }
    static let unsure = "I wasn't sure that was you, so I did nothing. Say it again, or type it. If this keeps happening, record your voice again in Settings › My voice."

    // MARK: Getting to know the owner

    /// Remembers how the owner sounds through this microphone, in place of what was recorded with it before.
    func learn(_ sentences: [[Float]], microphone: String) async throws {
        guard await load(), let model else { throw ToolError.failed("Couldn't get the voice model. Check your internet connection and try again.") }
        var each: [[Float]] = []
        for sentence in sentences { each.append(try await Self.numbers(of: await Self.speech(in: sentence), model)) }
        let average = Self.unit(each.reduce([Float](repeating: 0, count: CampPlusEmbedder.embeddingDim)) { zip($0, $1).map(+) })
        // Of the 40 people's own sentences none was this far off; with one by somebody else among them, 93% were.
        guard !each.isEmpty, each.allSatisfy({ CampPlusEmbedder.cosine($0, average) >= 0.5 }) else {
            throw ToolError.failed("Your sentences sounded too different from each other. Is someone else talking, or is it noisy? Please record them again.")
        }
        let new = Profile(microphone: microphone, numbers: average)
        try save(profiles.contains { $0.microphone == microphone } ? profiles.map { $0.microphone == microphone ? new : $0 } : profiles + [new])
    }

    func forget(_ profile: Profile) throws { try save(profiles.filter { $0 != profile }) }

    func save(_ new: [Profile]) throws {
        let own = file.deletingLastPathComponent(), files = FileManager.default
        if new.isEmpty { try files.removeItem(at: own) } else {
            try files.createDirectory(at: own, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(new).write(to: file, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        (profiles, recent) = (new, nil)
    }
}
