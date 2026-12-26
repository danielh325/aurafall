import SwiftUI

/// "Only my voice": tells the owner from other people in the room, so what those say is ignored and left out of the owner's requests.
/// It is not a lock. A recording or an AI copy of the owner's voice sounds the same to it, and so do some people. No audio is kept or sent anywhere.
@MainActor
final class VoiceCheck: ObservableObject {
    static var shared = VoiceCheck(folder: Agent.workDir)   // tests use one with a folder of its own

    enum Verdict {
        case owner
        case unsure        // not enough like the owner to do anything, but worth telling them
        case someoneElse
        case off           // not turned on, no voice recorded yet, or the model doesn't work

        /// Whether to do what this voice asks for.
        var isObeyed: Bool { self == .owner || self == .off }
    }
    enum State { case idle, loading, ready, failed }
    /// How the owner sounds through one microphone (see `VoiceModel`), averaged over a few sentences.
    struct Profile: Codable, Equatable { let microphone: String, voice: [Float] }

    @Published private(set) var state = State.idle
    @Published private(set) var profiles: [Profile]
    private let file: URL
    private(set) var model: VoiceModel?
    private var loading: Task<VoiceModel, Error>?
    private var unsureAt = Date.distantPast

    init(folder: URL) {
        (file, profiles) = (folder.appendingPathComponent("My voice/profiles.json"), [])
        guard let saved = try? Data(contentsOf: file) else { return }
        do { profiles = try JSONDecoder().decode([Profile].self, from: saved).filter { $0.voice.count == VoiceModel.size && $0.voice.allSatisfy(\.isFinite) } } catch {
            NSLog("Aurafall voice check: can't read the saved voice: \(error)")
        }
    }

    var isOn: Bool { AppSettings.shared.onlyMyVoice && !profiles.isEmpty }

    /// Gets the model ready, which takes a few seconds the very first time. False if that didn't work; the next call tries again.
    @discardableResult
    func load() async -> Bool {
        if model != nil { return true }
        let task = loading ?? Task { try await VoiceModel() }, failedBefore = state == .failed
        (loading, state) = (task, .loading)
        do { (model, state) = (try await task.value, .ready) } catch {
            NSLog("Aurafall voice check: model unavailable: \(error)")
            if isOn, !failedBefore { Session.shared.reply = "Couldn't get ready to recognize your voice, so I'm listening to everyone for now. You can try again in Settings › My voice." }
            state = .failed
        }
        loading = nil
        return model != nil
    }

    // MARK: Whose voice is it?

    /// Who says this (16 kHz mono)?
    func verdict(_ samples: [Float]) async -> Verdict { isOn ? await judge(samples) : .off }

    /// The same, also while the feature is turned off.
    func judge(_ samples: [Float]) async -> Verdict {
        guard await load(), let model else { return .off }
        let speech = Self.stretches(in: samples).flatMap { samples[$0] }
        guard !speech.isEmpty else { return .unsure }
        do { return verdict(on: try await model.numbers(of: speech), lasting: Double(speech.count) / Dictation.sampleRate) } catch {
            NSLog("Aurafall voice check: \(error)")
            return .off
        }
    }

    func verdict(on voice: [Float], lasting seconds: Double) -> Verdict {
        let score = likeness(voice), needed = Self.needed(for: seconds)
        return score >= needed ? .owner : score >= needed - Self.doubt ? .unsure : .someoneElse
    }

    /// How much this sounds like the owner through the microphone where it does most.
    func likeness(_ voice: [Float]) -> Float { profiles.map { VoiceModel.likeness($0.voice, voice) }.max() ?? -1 }

    /// How much like the owner it has to sound. The less was said, the less even the owner sounds like themselves.
    nonisolated static func needed(for seconds: Double) -> Float {
        let points: [(seconds: Double, score: Float)] = [(0.5, 0.20), (1, 0.25), (2, 0.33), (3, 0.37)]
        guard let next = points.firstIndex(where: { $0.seconds > seconds }) else { return points.last!.score }
        guard next > 0 else { return points[0].score }
        let (a, b) = (points[next - 1], points[next])
        return a.score + (b.score - a.score) * Float((seconds - a.seconds) / (b.seconds - a.seconds))
    }
    private nonisolated static let doubt: Float = 0.1

    /// Where somebody speaks, with pauses of 0.2 s or more between: silence says nothing about who it is.
    nonisolated static func stretches(in samples: [Float]) -> [Range<Int>] {
        let levels = AudioTap.levels(samples), loud = max(0.002, (levels.max() ?? 0) * 0.1), margin = 5
        let voiced = levels.indices.filter { i in levels[max(0, i - margin)...min(levels.count - 1, i + margin)].contains { $0 > loud } }
        return IndexSet(voiced).rangeView.map { $0.lowerBound * AudioTap.frame..<$0.upperBound * AudioTap.frame }
    }

    // MARK: Turned away

    /// Someone was ignored. Others can talk as much as they like, but if it may have been the owner after all the bar says so,
    /// and when that happens again right away it comes up and says what to do about it.
    func turnedAway(_ who: Verdict) {
        let session = Session.shared, shown = session.visibleReply ?? "", isAgain = Date().timeIntervalSince(unsureAt) < 30
        unsureAt = who == .unsure ? Date() : .distantPast
        guard who == .unsure else { return }
        guard isAgain else { return session.mention("Not sure that was you") }
        BarController.shared.reveal()
        if !shown.hasPrefix(Self.unsure) { session.reply = Self.unsure + (shown.isEmpty ? "" : "\n\n" + shown) }   // an answer or a question still on screen stays below
    }
    static let unsure = "I wasn't sure that was you, so I did nothing. Say it again, or type it. If this keeps happening, record your voice again in Settings › My voice."

    // MARK: Getting to know the owner

    /// Remembers how the owner sounds through this microphone, in place of what was recorded with it before.
    func learn(_ sentences: [[Float]], microphone: String) async throws {
        guard await load(), let model else { throw ToolError.failed("Couldn't get ready to recognize your voice. Quit \(AppName.current), open it again and try once more.") }
        var each: [[Float]] = []
        for sentence in sentences { each.append(try await model.numbers(of: Self.stretches(in: sentence).flatMap { sentence[$0] })) }
        let average = VoiceModel.unit(each.reduce([Float](repeating: 0, count: VoiceModel.size)) { zip($0, $1).map(+) })
        guard !each.isEmpty, each.allSatisfy({ VoiceModel.likeness($0, average) >= 0.55 }) else {
            throw ToolError.failed("Your sentences sounded too different from each other. Is someone else talking, or is it noisy? Please record them again.")
        }
        let new = Profile(microphone: microphone, voice: average)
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
        profiles = new
    }
}
