import Foundation
import Observation

/// When the Mac last learned the voice through this iPhone, nil if this iPhone doesn't know, and how many of `tests` new sentences it then recognized, if they were read.
nonisolated struct Trained: Codable, Equatable {
    var at: Date?
    var known = 0
    var tests = 0
}

/// Reads sentences aloud so that the Mac knows the voice through this iPhone: first those to learn from, then a few to see whether it did. They go to the Mac and nowhere else.
@Observable final class Training: Identifiable {
    enum Stage: Equatable {
        case before, checking, saving
        /// The voice is saved, and only the test is left.
        case learned
        /// `again`: what was wrong with it the last time.
        case sentence(String, number: Int, count: Int, isTest: Bool, again: String?)
        case over(known: Int, before: Int, tests: Int)
        case failed(String)
    }

    /// What ends the training, in words for the user.
    private struct Failure: Error { var text: String }

    /// How long things take. Tests can't wait that long.
    nonisolated struct Pace {
        var answer = 4.0, retry = 1.0
        var echo = 0.35   // the voice of the sentence before is still in the room
        var learned = 3.5
        var limit = 30.0
        var saving = 120.0   // a busy Mac can need a minute to learn a voice
    }

    /// So often in a row nobody said anything.
    private static let silences = 3
    private static let busy = String(localized: "Something else is using the sound right now.")
    private static let noConnection = String(localized: "No connection. Trying again")
    private static let oldMac = String(localized: "This needs the newest version on your Mac.")
    private static let macFirst = String(localized: "Your Mac doesn’t know your voice yet. On your Mac, open Settings › My voice, choose “Only me” and record it there. Then come back.")

    private(set) var stage = Stage.before
    /// Nil until the Mac has answered; until then `trouble` may say why.
    private(set) var state: VoiceState?
    private(set) var trouble: String?
    private(set) var trained: Trained? { didSet { keep(trained) } }
    /// This time.
    private(set) var isSaved = false
    /// As on the Mac, until the user says otherwise.
    var mandarin: Bool {
        get { chosen ?? state?.mandarin ?? false }
        set { chosen = newValue }
    }
    private var chosen: Bool?

    /// While something covers the sentence. What is said then isn't meant for the Mac, so the same sentence comes again afterwards.
    var isPaused = false { didSet { if isPaused { reading?.cancel() } } }
    var isReady: Bool { state?.status == "ready" }
    /// Whoever leaves now should know what becomes of it.
    var isUnderway: Bool {
        switch stage {
        case .checking, .saving, .learned, .sentence: true
        case .before, .over, .failed: false
        }
    }

    private let mac: Mac, pace: Pace
    private let keep: (Trained?) -> Void
    /// Nil if the owner of this iPhone holds it, otherwise why that isn't certain, or "" if they changed their mind.
    private let owner: () async -> String?
    private let record: () async throws -> [Int16]?
    private var running: Task<Void, Never>?
    private var reading: Task<[Int16]?, any Error>?

    init(_ mac: Mac, trained: Trained?, pace: Pace = Pace(), keep: @escaping (Trained?) -> Void, owner: @escaping () async -> String?, record: @escaping () async throws -> [Int16]?) {
        (self.mac, self.trained, self.pace, self.keep, self.owner, self.record) = (mac, trained, pace, keep, owner, record)
    }

    /// Asks what the Mac knows until it answers, as the iPhone may just be finding its way back to it.
    func look() async {
        while state == nil, !Task.isCancelled {
            do {
                let new = try await mac.voice(within: pace.answer)
                (state, trouble) = (new, nil)
                if new.isKnown == false { trained = nil } else if new.isKnown == true, trained == nil { trained = Trained() }
                if !isReady { stage = .failed(Self.macFirst) }
            } catch let no as Refused {
                stage = .failed(Self.words(no))
                return
            } catch {
                trouble = (error as? NotReady).map { $0.why ?? String(localized: "Aurafall isn’t open on your Mac.") } ?? Self.noConnection
                try? await Task.sleep(for: .seconds(pace.retry))
            }
        }
    }

    func begin() {
        running?.cancel()
        stage = .checking
        running = Task {
            do { try await run() } catch {
                if !Task.isCancelled, let failure = error as? Failure { stage = .failed(failure.text) }
            }
        }
    }

    func stop() { running?.cancel() }

    /// Something else needs the sound, such as a call.
    func interrupt() {
        guard case .sentence = stage else { return }
        stop()
        stage = .failed(Self.busy)
    }

    private func run() async throws {
        // Whoever teaches the Mac a voice is its user from then on.
        if let why = await owner() {
            try Task.checkCancellation()
            stage = why.isEmpty ? .before : .failed(why)
            return
        }
        let mandarin = mandarin
        let all = try await ask { try await self.mac.beginVoice(mandarin: mandarin, within: $0) }
        if all.status == "macFirst" { throw Failure(text: Self.macFirst) }
        guard let id = all.id, let sentences = all.sentences?.map(\.text), let lessons = all.lessons, 0 < lessons, lessons < sentences.count else { throw Failure(text: Self.oldMac) }
        isSaved = false
        for n in 0 ..< lessons { _ = try await read(n, sentences, lessons, id) }
        while true {
            stage = .saving
            let learned = try await ask(for: pace.saving) { try await self.mac.learnVoice(id, within: $0) }
            if learned.status == "ok" { break }
            if learned.status == "different" {
                throw Failure(text: String(localized: "This sounds quite different from the voice your Mac knows, so nothing was saved. On your Mac, open Settings › My voice and train it there once more, then try again here."))
            }
            guard learned.status == "again", let which = learned.which, !which.isEmpty, which.allSatisfy(sentences.indices.contains) else { throw Failure(text: Self.oldMac) }
            for n in which { _ = try await read(n, sentences, lessons, id) }
        }
        trained = Trained(at: .now)
        isSaved = true
        stage = .learned
        try await Task.sleep(for: .seconds(pace.learned))
        var known = 0, before = 0
        for n in lessons ..< sentences.count {
            let result = try await read(n, sentences, lessons, id)
            if result.now == true { known += 1 }
            if result.before == true { before += 1 }
        }
        let tests = sentences.count - lessons
        trained = Trained(at: trained?.at, known: known, tests: tests)
        stage = .over(known: known, before: before, tests: tests)
    }

    /// Shows a sentence until the Mac has it.
    private func read(_ n: Int, _ sentences: [String], _ lessons: Int, _ id: String) async throws -> ReadAloud {
        let isTest = n >= lessons
        var again: String?, silent = 0
        while true {
            while isPaused { try await Task.sleep(for: .milliseconds(100)) }
            stage = .sentence(sentences[n], number: isTest ? n - lessons + 1 : n + 1, count: isTest ? sentences.count - lessons : lessons, isTest: isTest, again: again)
            try await Task.sleep(for: .seconds(pace.echo))
            if isPaused { continue }
            let sound: [Int16]?
            do { sound = try await hear() } catch {
                try Task.checkCancellation()
                if error is CancellationError { continue }   // paused
                throw Failure(text: Self.busy)
            }
            guard let sound else {
                silent += 1
                if silent == Self.silences { throw Failure(text: String(localized: "I didn’t hear anything.")) }
                again = String(localized: "I couldn’t hear that well. Please read it once more.")
                continue
            }
            silent = 0
            let result = try await ask { try await self.mac.readAloud(id, n, sound, within: $0) }
            if result.status == "ok" { return result }
            again = result.why == "words" ? String(localized: "That didn’t sound like this sentence. Please read it once more.") : String(localized: "I couldn’t hear that well. Please read it once more.")
        }
    }

    private func hear() async throws -> [Int16]? {
        let new = Task { try await record() }
        reading = new
        defer { reading = nil }
        return try await withTaskCancellationHandler { try await new.value } onCancel: { new.cancel() }
    }

    /// Asks again if there is no answer. That does no harm: the Mac takes the newest recording of a sentence, and learns only once from them all.
    private func ask<T>(for limit: TimeInterval? = nil, _ attempt: (TimeInterval) async throws -> T) async throws -> T {
        do {
            let answer = try await untilAnswered(within: limit ?? pace.limit, pause: { try? await Task.sleep(for: .seconds($0)) }) { left in
                // With a reason of its own the Mac has ended the training.
                do { return try await attempt(left) } catch let no as NotReady { throw no.why.map { Refused(status: 503, message: $0) } ?? no }
            }
            try Task.checkCancellation()
            guard let answer else { throw Failure(text: String(localized: "Your Mac didn’t answer. Check the connection and open Aurafall on your Mac.")) }
            return answer
        } catch let no as Refused { throw Failure(text: Self.words(no)) }
    }

    private static func words(_ no: Refused) -> String { no.status == 404 ? oldMac : no.message }
}
