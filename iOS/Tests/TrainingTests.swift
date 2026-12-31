import Foundation
import Synchronization
import Testing
@testable import Jarvis

@MainActor struct TrainingTests {
    private nonisolated static let ready = #"{"status":"ready","isUsed":true,"mandarin":true,"isKnown":false}"#
    private nonisolated static let begun = #"{"status":"ready","id":"t","lessons":2,"sentences":[{"text":"One.","size":"short"},{"text":"Two.","size":"short"},{"text":"Three.","size":"short"}]}"#
    private static let pace = Training.Pace(answer: 2, retry: 0.02, echo: 0, learned: 0, limit: 5)

    /// Which sentence was sent, or which other request.
    private static func steps(_ server: Server) -> [String] { server.requests.filter { $0.path != "/v1/voice" }.map { $0.headers["x-index"] ?? String($0.path.dropFirst("/v1/voice/".count)) } }

    private func training(_ server: Server, trained: Trained? = nil, pace: Training.Pace = Self.pace, owner: String? = nil, keep: @escaping (Trained?) -> Void = { _ in }, record: @escaping () async throws -> [Int16]? = { [1, 2, 3] }) -> Training {
        Training(Mac(server.address, token: "secret"), trained: trained, pace: pace, keep: keep, owner: { owner }, record: record)
    }

    private func end(_ training: Training) async throws {
        for _ in 0 ..< 1_000 where training.isUnderway { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!training.isUnderway)
    }

    @Test func readsUntilTheMacKnowsTheVoice() async throws {
        let learns = Mutex(0), firsts = Mutex(0)
        let server = try await Server { request, _ in
            switch (request.path, request.headers["x-index"]) {
            case ("/v1/voice", _): .reply(200, Self.ready)
            case ("/v1/voice/begin", _): .reply(200, Self.begun)
            case ("/v1/voice/learn", _): .reply(200, learns.withLock { $0 += 1; return $0 } == 1 ? #"{"status":"again","which":[1]}"# : #"{"status":"ok"}"#)
            case (_, "0"): .reply(200, firsts.withLock { $0 += 1; return $0 } == 1 ? #"{"status":"again","why":"words"}"# : #"{"status":"ok"}"#)
            case (_, "2"): .reply(200, #"{"status":"ok","now":true,"before":false}"#)
            default: .reply(200, #"{"status":"ok"}"#)
            }
        }
        var kept: Trained?
        let training = training(server, trained: Trained(at: .now, known: 4, tests: 4), keep: { kept = $0 })
        await training.look()
        #expect(training.isReady && training.mandarin && training.trained == nil)   // the Mac has forgotten the voice
        training.begin()
        try await end(training)
        #expect(training.stage == .over(known: 1, before: 0, tests: 1))
        #expect(Self.steps(server) == ["begin", "0", "0", "1", "learn", "1", "learn", "2"])
        #expect(training.isSaved && kept?.known == 1 && kept?.tests == 1 && kept?.at != nil)
    }

    /// A busy Mac needs longer to learn a voice than for anything else.
    @Test func waitsLongerWhileTheMacLearns() async throws {
        let asked = Mutex<Date?>(nil)
        let server = try await Server { request, _ in
            switch request.path {
            case "/v1/voice": .reply(200, Self.ready)
            case "/v1/voice/begin": .reply(200, Self.begun)
            case "/v1/voice/learn": asked.withLock { $0 = $0 ?? .now; return $0!.timeIntervalSinceNow } > -3 ? .hangUp : .reply(200, #"{"status":"ok"}"#)
            default: .reply(200, #"{"status":"ok","now":true,"before":true}"#)
            }
        }
        let training = training(server, pace: .init(answer: 2, retry: 0.02, echo: 0, learned: 0, limit: 2, saving: 20))
        await training.look()
        training.begin()
        try await end(training)
        #expect(training.stage == .over(known: 1, before: 1, tests: 1))
    }

    @Test(arguments: [#"{"status":"different"}"#, #"{"status":"again","which":[]}"#, #"{"status":"again","which":[9]}"#]) func savesNothingUnlessTheMacDid(answer: String) async throws {
        let server = try await Server { request, _ in
            .reply(200, request.path == "/v1/voice" ? Self.ready : request.path == "/v1/voice/begin" ? Self.begun : request.path == "/v1/voice/learn" ? answer : #"{"status":"ok"}"#)
        }
        let training = training(server)
        await training.look()
        training.begin()
        try await end(training)
        guard case .failed = training.stage else { Issue.record("\(training.stage)"); return }
        #expect(!training.isSaved && training.trained == nil)
    }

    @Test func onlyTheOwnerCanBegin() async throws {
        let server = try await Server { _, _ in .reply(200, Self.ready) }
        for (why, stage) in [("No passcode.", Training.Stage.failed("No passcode.")), ("", .before)] {
            let training = training(server, owner: why)
            await training.look()
            training.begin()
            try await end(training)
            #expect(training.stage == stage)
        }
        #expect(Self.steps(server).isEmpty)
    }

    @Test func givesUpWhenNobodyReads() async throws {
        let server = try await Server { request, _ in .reply(200, request.path == "/v1/voice" ? Self.ready : Self.begun) }
        var times = 0
        let training = training(server, record: { times += 1; return nil })
        await training.look()
        training.begin()
        try await end(training)
        #expect(training.stage == .failed("I didn’t hear anything.") && times == 3)
        #expect(Self.steps(server) == ["begin"])
    }

    @Test func whatIsSaidDuringAPauseIsNotSent() async throws {
        let server = try await Server { request, _ in .reply(200, request.path == "/v1/voice" ? Self.ready : request.path == "/v1/voice/begin" ? Self.begun : #"{"status":"ok","now":true,"before":true}"#) }
        var times = 0
        let training = training(server, record: {
            times += 1
            if times == 1 { try await Task.sleep(for: .seconds(30)) }   // still reading when the pause begins
            return [1]
        })
        await training.look()
        training.begin()
        for _ in 0 ..< 500 where times == 0 { try await Task.sleep(for: .milliseconds(10)) }
        training.isPaused = true
        try await Task.sleep(for: .milliseconds(200))
        #expect(times == 1 && Self.steps(server) == ["begin"])
        training.isPaused = false
        try await end(training)
        #expect(Self.steps(server) == ["begin", "0", "1", "learn", "2"])
    }

    @Test func saysWhyItIsNotPossible() async throws {
        let old = try await Server { _, _ in .reply(404, #"{"error":"Not found."}"#) }, unknown = try await Server { _, _ in .reply(200, #"{"status":"macFirst"}"#) }
        for (server, words) in [(old, "newest version"), (unknown, "My voice")] {
            let training = training(server)
            await training.look()
            guard case .failed(let why) = training.stage else { Issue.record("\(training.stage)"); continue }
            #expect(why.contains(words) && !training.isReady)
        }
    }

    @Test func theMacsReasonEndsIt() async throws {
        let server = try await Server { request, _ in
            request.path == "/v1/voice" ? .reply(200, Self.ready) : request.path == "/v1/voice/begin" ? .reply(200, Self.begun) : .reply(503, #"{"error":"The disk is full."}"#)
        }
        let training = training(server)
        await training.look()
        training.begin()
        try await end(training)
        #expect(training.stage == .failed("The disk is full.") && Self.steps(server) == ["begin", "0"])
    }
}

extension TrainingTests {
    @Test func learningStatusIsOptionalAndPauseAppliesOnlyToAudio() async throws {
        let old = try JSONDecoder().decode(VoiceState.self, from: Data(Self.ready.utf8))
        #expect(old.learning == nil && old.learnedRequests == nil)
        let server = try await Server { request, _ in
            request.path == "/v1/voice" ? .reply(200, #"{"status":"ready","learning":true,"learnedRequests":4}"#) : .reply(200, #"{"status":"accepted"}"#)
        }
        let mac = Mac(server.address)
        let state = try await mac.voice(within: 5)
        #expect(state.learning == true && state.learnedRequests == 4)
        let defaults = UserDefaults.standard, key = "pauseVoiceLearning", prior = defaults.object(forKey: key)
        defer { defaults.set(prior, forKey: key) }
        defaults.set(true, forKey: key)
        _ = try await mac.say(Request(spoken: [1, 2, 3]), within: 5)
        #expect(server.requests.last?.headers["x-pause-learning"] == "1")
        _ = try await mac.say(Request(typed: "hello"), within: 5)
        #expect(server.requests.last?.headers["x-pause-learning"] == nil)
        defaults.set(false, forKey: key)
        _ = try await mac.say(Request(spoken: [1, 2, 3]), within: 5)
        #expect(server.requests.last?.headers["x-pause-learning"] == nil)
    }
}
