import SwiftUI

/// Tells the owner, and the guests whose voices they added, from other people in the room, so what those say is ignored and left out of requests.
/// It is not a lock. A recording or an AI copy of a voice sounds the same to it, and so do some people. The voices never leave this Mac.
@MainActor
final class VoiceCheck: ObservableObject {
    static var shared = VoiceCheck(folder: Agent.workDir)   // tests use one with a folder of its own

    enum Verdict: Equatable {
        case owner
        case guest(String)
        case several([String?])   // each of them counts; nil is the owner
        case unsure        // not enough like either to do anything, but worth telling them
        case someoneElse
        case off           // not turned on, no voice recorded yet, or the model doesn't work

        /// Whether to do what this voice asks for.
        var isObeyed: Bool { self != .unsure && self != .someoneElse }
        /// For Claude, if it isn't just the user.
        var note: String? {
            switch self {
            case .guest(let name): "[\(name) says this, not the user. The user lets them use \(AppName.current).]"
            case .several(let people): "[Several people say this\(people.contains(nil) ? "; Me is the user" : ", not the user"). The user lets them use \(AppName.current).]"
            default: nil
            }
        }
    }
    enum State { case idle, loading, ready, failed }
    /// How somebody sounds through one microphone.
    struct Profile: Codable, Equatable {
        let microphone: String
        /// See `VoiceModel`; averaged over a few sentences.
        var voice: [Float]
        /// Nil is the owner of this Mac.
        var guest: String?
        /// Three seconds of them for `VoiceFilter`, 16 bits a sample. Voices recorded before there was one don't have it.
        var sample: Data?
        /// Recorded through a phone, whose name `microphone` then is. It only counts for what is said into that phone.
        var isPhone: Bool?
        /// How many rounds of `VoiceTraining` are in it. Nil: only the four sentences of earlier versions.
        var rounds: Int?
        /// Earlier versions saved a name that macOS makes up at every launch. It stays in the file: `fingerprint` includes it, so without it unlocking would need the password again.
        var isMicrophoneKnown: Bool { !microphone.hasPrefix("CADefaultDeviceAggregate") }
    }

    @Published private(set) var state = State.idle
    @Published private(set) var profiles: [Profile]
    private let file: URL
    var adaptationFile: URL { file.deletingLastPathComponent().appendingPathComponent("adaptation.json") }
    @Published var adaptation = VoiceAdaptation()
    @Published var adaptationError = false
    var generation = UUID()
    private var model: VoiceModel?, filter: VoiceFilter?
    private var loading: Task<(VoiceModel, VoiceFilter?), Error>?
    private var keys: [Data: VoiceFilter.Key] = [:]
    private var unsureAt = Date.distantPast
    /// The one that was opened last. Everyone sounds a little different through each.
    var microphone: String?

    init(folder: URL) {
        (file, profiles) = (folder.appendingPathComponent("My voice/profiles.json"), [])
        guard let saved = try? Data(contentsOf: file) else { return }
        do { profiles = try JSONDecoder().decode([Profile].self, from: saved).filter { $0.voice.count == VoiceModel.size && $0.voice.allSatisfy(\.isFinite) } } catch {
            NSLog("Aurafall voice check: can't read the saved voice: \(error)")
        }
        if isOwnerKnown { adaptation = VoiceAdaptation.read(adaptationFile) }
    }

    /// The phone that what is looked at was said into; nil: this Mac.
    @TaskLocal nonisolated static var phone: PhoneEar?

    var isOn: Bool { AppSettings.shared.onlyMyVoice && isOwnerKnown }
    var isOwnerKnown: Bool { profiles.contains { $0.guest == nil && $0.isPhone != true } }

    /// Everyone whose voice was recorded, the owner first.
    private var names: [String?] { profiles.map(\.guest).reduce(into: [nil]) { if !$0.contains($1) { $0.append($1) } } }
    var guests: [String] { names.compactMap(\.self) }
    /// Those who count now, with how they sound through each microphone. Guests don't once the owner has left the Mac.
    var people: [(guest: String?, profiles: [Profile])] {
        names.filter { $0 == nil || AppSettings.shared.alsoGuests && !Away.isUserGone() }.map { name in (name, profiles.filter { $0.guest == name }) }
    }

    var listensTo: String {
        guard AppSettings.shared.alsoGuests, let first = guests.first else { return "Listening only to you" }
        return "Listening to you and \(guests.count == 1 ? first : "\(guests.count) others")"
    }

    /// Gets the models ready, which takes a few seconds the very first time. False if that didn't work; the next call tries again.
    @discardableResult
    func load() async -> Bool {
        if model != nil { return true }
        let task = loading ?? Task { (try await VoiceModel(), await Self.loadFilter()) }, failedBefore = state == .failed
        (loading, state) = (task, .loading)
        do {
            (model, filter) = try await task.value
            state = .ready
        } catch {
            NSLog("Aurafall voice check: model unavailable: \(error)")
            if isOn, !failedBefore { Session.shared.reply = "Couldn't get ready to recognize your voice, so I'm listening to everyone for now. You can try again in Settings › My voice." }
            state = .failed
        }
        loading = nil
        if isOn { for person in people { _ = await stream(for: person.profiles) } }   // the first request shouldn't wait for this
        return model != nil
    }

    private static func loadFilter() async -> VoiceFilter? {
        do { return try await VoiceFilter() } catch {
            NSLog("Aurafall voice check: no filter, so voices at the same moment stay mixed: \(error)")
            return nil
        }
    }

    func numbers(of speech: [Float]) async throws -> [Float] {
        guard let model else { throw ToolError.failed("The voice model isn't loaded.") }
        return try await model.numbers(of: speech)
    }

    /// Takes everybody else out of a recording. Nil if they were recorded before there was a filter, or it doesn't work.
    func stream(for person: [Profile]) async -> VoiceFilter.Stream? {
        let name = Self.phone?.name, usable = person.filter { $0.sample != nil && ($0.isPhone != true || $0.microphone == name) }
        guard let filter, let sample = (usable.last { name != nil && $0.isPhone == true } ?? usable.last { $0.isPhone != true && $0.microphone == microphone } ?? usable.last)?.sample else { return nil }
        if let key = keys[sample] { return VoiceFilter.Stream(filter, key) }
        do {
            let key = try await Task.detached { try filter.key(for: Self.sound(of: sample)) }.value
            if profiles.contains(where: { $0.sample == sample }) { keys[sample] = key }
            return VoiceFilter.Stream(filter, key)
        } catch {
            NSLog("Aurafall voice check: \(error)")
            return nil
        }
    }
    nonisolated static func data(of sound: [Float]) -> Data { sound.map { Int16(max(-1, min(1, $0)) * 32_767) }.withUnsafeBytes { Data($0) } }
    nonisolated static func sound(of data: Data) -> [Float] {
        let samples = data.withUnsafeBytes { bytes in (0..<data.count / 2).map { Float(bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) / 32_767 } }
        return (0..<VoiceFilter.sampleLength).map { samples.indices.contains($0) ? samples[$0] : 0 }
    }

    // MARK: Whose voice is it?

    /// Going by all of it as it is, which is quick. With more than one voice in it only `OwnWords` can tell.
    func verdict(_ samples: [Float]) async -> Verdict { isOn ? await judge(samples) : .off }
    /// The same, also while everyone counts.
    func judge(_ samples: [Float]) async -> Verdict {
        guard await load() else { return cannotTell }
        let speech = Self.stretches(in: samples).flatMap { samples[$0] }
        guard !speech.isEmpty else { return .unsure }
        do {
            let voice = try await numbers(of: speech), each = people.map { verdict(on: voice, lasting: Double(speech.count) / Dictation.sampleRate, of: $0.guest) }
            return each.first(where: \.isObeyed) ?? (each.contains(.unsure) ? .unsure : .someoneElse)
        } catch {
            NSLog("Aurafall voice check: \(error)")
            return cannotTell
        }
    }
    /// If the model doesn't work, everyone counts, but not at a Mac that its owner has left.
    private var cannotTell: Verdict { Away.isUserGone() ? .someoneElse : .off }

    /// Whether somebody who counts may be talking in it while others do: then it sounds like them, but less than usual.
    func mayBeMixed(_ samples: [Float]) async -> Bool {
        do {
            for part in OwnWords.parts(of: 0..<samples.count) {
                let voice = try await numbers(of: Array(samples[part]))
                if people.contains(where: { Self.mixed.contains(likeness(voice, to: $0.guest)) }) { return true }
            }
        } catch { NSLog("Aurafall voice check: \(error)") }
        return false
    }

    /// `guest`: whose voice it may be; nil is the owner.
    func verdict(on voice: [Float], lasting seconds: Double, of guest: String? = nil) -> Verdict {
        let score = likeness(voice, to: guest), needed = Self.needed(for: seconds)
        guard score >= needed - Self.doubt, !names.contains(where: { $0 != guest && likeness(voice, to: $0) > score }) else { return .someoneElse }
        return score < needed ? .unsure : guest.map(Verdict.guest) ?? .owner
    }

    /// How much this sounds like them through the microphone where it does most.
    /// What was only recorded through a phone sounds like that phone too, and so does everybody who uses it. Together with the recordings from the Mac it is mostly the person.
    func likeness(_ voice: [Float], to guest: String? = nil, among profiles: [Profile]? = nil) -> Float {
        let theirs = (profiles ?? self.profiles).filter { $0.guest == guest }, mac = theirs.filter { $0.isPhone != true }.map(\.voice)
        let here = mac.map { VoiceModel.likeness($0, voice) }.max() ?? -1
        guard let name = Self.phone?.name, !mac.isEmpty, let own = theirs.last(where: { $0.isPhone == true && $0.microphone == name })?.voice else { return here }
        return max(here, VoiceModel.likeness(Self.average([Self.average(mac), own]), voice) - Self.phoneMargin)
    }
    /// Measured with 23 people, taught through a clear microphone and heard through a very muffled one. Known from the clear one alone, people got through 4 times in 5.
    /// Averaged with the muffled one it is 9 in 10 and more, and with this margin strangers get through about as rarely as at the Mac.
    /// The two recordings of one person were alike by 0.51 or more, those of two people by 0.33 or less.
    private static let phoneMargin: Float = 0.05
    static func average(_ voices: [[Float]]) -> [Float] { VoiceModel.unit(voices.reduce([Float](repeating: 0, count: VoiceModel.size)) { zip($0, $1).map(+) }) }

    /// Why somebody was turned away, for the list on their phone: how alike the voice was, how alike it has to be, and whether it was more like another one that is saved.
    func report(on samples: [Float]) async -> (like: Float, needed: Float, isOther: Bool)? {
        let speech = Self.stretches(in: samples).flatMap { samples[$0] }
        guard !speech.isEmpty, await load(), let voice = try? await numbers(of: speech) else { return nil }
        let like = people.map { likeness(voice, to: $0.guest) }.max() ?? -1
        return (like, Self.needed(for: Double(speech.count) / Dictation.sampleRate), profiles.contains { $0.guest != nil && likeness(voice, to: $0.guest) > like })
    }

    /// How much like them it has to sound. The less was said, the less even they sound like themselves.
    nonisolated static func needed(for seconds: Double) -> Float {
        let points: [(seconds: Double, score: Float)] = [(0.5, 0.20), (1, 0.25), (2, 0.33), (3, 0.37)]
        guard let next = points.firstIndex(where: { $0.seconds > seconds }) else { return points.last!.score }
        guard next > 0 else { return points[0].score }
        let (a, b) = (points[next - 1], points[next])
        return a.score + (b.score - a.score) * Float((seconds - a.seconds) / (b.seconds - a.seconds))
    }
    private nonisolated static let doubt: Float = 0.1, mixed: Range<Float> = 0.15..<0.45

    /// Where somebody speaks, with pauses of 0.2 s or more between: silence says nothing about who it is.
    /// `known`: how loud speech is there. Then every sound that loud counts, as `OwnWords` asks several times a second and goes by the voice anyway.
    nonisolated static func stretches(in samples: [Float], over known: Float? = nil) -> [Range<Int>] {
        let levels = AudioTap.levels(samples), loud = known ?? Self.loud(levels: levels), margin = 5
        let hum = levels.isEmpty || known != nil ? 0 : levels.sorted()[levels.count / 5], detector = 2 * hum > loud ? SpeechDetector() : nil
        // A loud fan isn't somebody speaking. What doesn't stand out from it has to sound like a voice.
        let isSpeech = levels.indices.map { i in
            let isVoice = detector?.hear(samples[i * AudioTap.frame..<(i + 1) * AudioTap.frame]) == true || detector?.hearsVoice == true
            return levels[i] > loud && (levels[i] > 2 * hum || isVoice)
        }
        let voiced = levels.indices.filter { i in isSpeech[max(0, i - margin)...min(levels.count - 1, i + margin)].contains(true) }
        return IndexSet(voiced).rangeView.map { $0.lowerBound * AudioTap.frame..<$0.upperBound * AudioTap.frame }
    }
    /// How loud speech is at least in this recording.
    nonisolated static func loud(_ samples: [Float]) -> Float { loud(levels: AudioTap.levels(samples)) }
    nonisolated static func loud(levels: [Float]) -> Float { max(0.002, (levels.max() ?? 0) * 0.1) }

    // MARK: Turned away

    /// Someone was ignored. Others can talk as much as they like, but if it may have been the owner after all the bar says so,
    /// and when that happens again right away what to do about it. It never says so aloud.
    func turnedAway(_ who: Verdict) {
        let isAgain = Date().timeIntervalSince(unsureAt) < 30
        unsureAt = who == .unsure ? Date() : .distantPast
        guard who == .unsure else { return }
        Session.shared.mention(isAgain ? Self.stillUnsure : Self.unsure)
    }
    static let unsure = "Not sure that was you", stillUnsure = "Not sure that was you. More voice training helps: Settings › My voice"

    // MARK: Getting to know somebody

    /// Each sentence of one person sounds at least this much like all of them; different people don't sound as much alike as `same`.
    private static let alike: Float = 0.55, same: Float = 0.6
    /// More would make later rounds count for next to nothing, and voices change.
    private static let mostRounds = 4

    /// One sentence of somebody: only where they speak, and how that sounds.
    struct Sentence {
        let speech: [Float], voice: [Float]
        var seconds: Double { Double(speech.count) / Dictation.sampleRate }
    }
    func sentence(_ sound: [Float]) async throws -> Sentence {
        guard await load() else { throw ToolError.failed("Couldn't get ready to recognize voices. Quit \(AppName.current), open it again and try once more.") }
        let speech = Self.stretches(in: sound).flatMap { sound[$0] }
        return Sentence(speech: speech, voice: try await numbers(of: speech))
    }

    /// Which of these don't sound like the others. Little was said in the short ones, so they needn't sound as much like them.
    static func odd(among all: [Sentence]) -> [Int] {
        guard all.count > 2 else { return [] }
        return all.indices.filter { n in
            VoiceModel.likeness(all[n].voice, average(all.enumerated().filter { $0.offset != n }.map(\.element.voice))) < needed(for: all[n].seconds) + oddMargin
        }
    }
    private static let oddMargin: Float = 0.1

    /// How much a voice sounds like the owner's as this Mac knows it.
    func resemblance(of all: [Sentence]) -> Float { Self.$phone.withValue(nil) { likeness(Self.average(all.map(\.voice))) } }

    /// Remembers how the owner, or this guest, sounds through this microphone, in place of what was recorded with it before. `adds`: together with that.
    func learn(_ sentences: [[Float]], microphone: String, guest: String? = nil, isPhone: Bool = false, adds: Bool = false) async throws {
        var all: [Sentence] = []
        for one in sentences { all.append(try await sentence(one)) }
        try await learn(all, microphone: microphone, guest: guest, isPhone: isPhone, adds: adds)
    }
    func learn(_ sentences: [Sentence], microphone: String, guest: String? = nil, isPhone: Bool = false, adds: Bool = false) async throws {
        let speech = sentences.map(\.speech), each = sentences.map(\.voice), voice = Self.average(each)
        var noisy: [[Float]] = []
        for said in speech { noisy.append(try await numbers(of: Self.nextToFan(said))) }
        guard !each.isEmpty, adds || each.allSatisfy({ VoiceModel.likeness($0, voice) >= Self.alike }) else {   // `odd` has looked at those that are added
            throw ToolError.failed("The sentences sounded too different from each other. Is someone else talking, or is it noisy? Please record them again.")
        }
        if let known = names.first(where: { $0 != guest && likeness(voice, to: $0) >= Self.same }) {
            throw ToolError.failed("That sounds like \(known ?? "you"), whose voice is recorded already. Two people need two voices.")
        }
        // The filter has to run once for every three seconds of it, on all of it. About as much as four sentences has always been enough.
        let longest = speech.sorted { $0.count > $1.count }.prefix(3)
        let best = try await bestSample(of: Array((adds ? Array(longest) : speech).flatMap(\.self).prefix(Int(16 * Dictation.sampleRate))))
        var new = Profile(microphone: microphone, voice: Self.average([voice, Self.average(noisy)]), guest: guest, sample: best?.sample, isPhone: isPhone ? true : nil, rounds: adds ? 1 : nil)
        func isReplaced(_ old: Profile) -> Bool { old.guest == guest && (old.isPhone == true) == isPhone && (old.microphone == microphone || !old.isMicrophoneKnown) }
        // Another round counts as much as each one before. A voice that isn't like what was saved takes its place: then that was somebody else, or went wrong.
        if adds, let old = profiles.last(where: { isReplaced($0) && $0.isMicrophoneKnown }), VoiceModel.likeness(old.voice, new.voice) >= Self.alike {
            let rounds = min(old.rounds ?? 1, Self.mostRounds)
            (new.voice, new.rounds) = (VoiceModel.unit(zip(old.voice, new.voice).map { $0 * Float(rounds) + $1 }), rounds + 1)
        }
        try save(profiles.filter { !isReplaced($0) } + [new])
        // Enrollment already ran the filter on this exact sample.
        if let best { keys[best.sample] = best.key }
    }

    /// Who is only known from quiet rooms isn't recognized well anywhere else. The noise is as strong in every octave (Paul Kellet's filter) and 5 dB quieter than the voice.
    nonisolated static func nextToFan(_ speech: [Float]) -> [Float] {
        var (a, b, c) = (Float(0), Float(0), Float(0))
        let noise = speech.map { _ in
            let white = Float.random(in: -1...1)
            (a, b, c) = (0.99765 * a + 0.0990460 * white, 0.963 * b + 0.2965164 * white, 0.57 * c + 1.0526913 * white)
            return a + b + c + 0.1848 * white
        }
        let share = 0.56 * AudioTap.level(speech) / max(1e-9, AudioTap.level(noise))
        return zip(speech, noise).map { $0 + share * $1 }
    }

    /// The three seconds by which the filter recognizes the rest best: by some of them, it takes the same person for somebody else.
    private func bestSample(of speech: [Float]) async throws -> (sample: Data, key: VoiceFilter.Key)? {
        guard let filter else { return nil }
        let length = VoiceFilter.sampleLength, levels = AudioTap.levels(speech), loud = Self.loud(levels: levels)
        var best: (sample: Data, key: VoiceFilter.Key, left: Int)?
        for start in stride(from: 0, through: max(0, speech.count - length), by: length) {
            let clip = speech[start..<min(speech.count, start + length)]
            let data = Self.data(of: Array(clip) + [Float](repeating: 0, count: length - clip.count))
            let key = try await Task.detached { try filter.key(for: Self.sound(of: data)) }.value
            let heard = try await VoiceFilter.Stream(filter, key).hear(speech)
            let left = zip(levels, AudioTap.levels(heard)).filter { $0 > loud && $1 > $0 / 3 }.count
            if left > best?.left ?? -1 { best = (data, key, left) }
        }
        return best.map { ($0.sample, $0.key) }
    }

    func forget(_ profile: Profile) throws { try save(profiles.filter { $0 != profile }) }

    func save(_ new: [Profile]) throws {
        let own = file.deletingLastPathComponent(), files = FileManager.default
        if new != profiles {
            // Never inherit observations from a different enrollment.
            if files.fileExists(atPath: adaptationFile.path) { try files.removeItem(at: adaptationFile) }
            generation = UUID()
            adaptation = VoiceAdaptation()
            adaptationError = false
        }
        if new.isEmpty {
            if files.fileExists(atPath: own.path) { try files.removeItem(at: own) }
        } else {
            try files.createDirectory(at: own, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(new).write(to: file, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        profiles = new
        keys = keys.filter { sample, _ in new.contains { $0.sample == sample } }
    }
}
