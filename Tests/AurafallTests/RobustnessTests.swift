import Foundation
import Testing
@testable import Aurafall

/// What could stop the app or make it stand still.
struct RobustnessTests {
    /// A pipe holds 64 KB. Whoever sends more doesn't wait for the other side to read, and everything arrives in order.
    @Test func sendingToClaudeHoldsUpNobody() async throws {
        let pipe = Pipe(), outbox = Outbox(pipe.fileHandleForWriting)
        let picture = Data(repeating: 0x61, count: 300_000) + [0x0A], last = Data("last\n".utf8)
        let started = ContinuousClock.now
        outbox.send(picture) { Issue.record($0) }
        outbox.send(last) { Issue.record($0) }
        outbox.close()
        #expect(ContinuousClock.now - started < .milliseconds(500))
        let arrived = try await Task.detached { try pipe.fileHandleForReading.readToEnd() }.value
        #expect(arrived == picture + last)
    }

    @Test func sendingToNobodyIsReported() async throws {
        signal(SIGPIPE, SIG_IGN)   // as the app does
        let pipe = Pipe(), outbox = Outbox(pipe.fileHandleForWriting)
        try pipe.fileHandleForReading.close()
        let problem = await withCheckedContinuation { (done: CheckedContinuation<String, Never>) in
            outbox.send(Data("hello\n".utf8)) { done.resume(returning: "\($0)") }
        }
        #expect(!problem.isEmpty)
    }

    /// macOS sometimes never answers when it is asked for a picture.
    @Test func aCallThatNeverComesBackIsGivenUp() async throws {
        let started = ContinuousClock.now
        await #expect(throws: ToolError.self) {
            try await within(.milliseconds(100), else: "Too late") { try await Task.sleep(for: .seconds(60)) }
        }
        #expect(ContinuousClock.now - started < .seconds(10))
        #expect(try await within(.seconds(10), else: "Too late") { 7 } == 7)
        await #expect(throws: CocoaError.self) {
            try await within(.seconds(10), else: "Too late") { throw CocoaError(.fileNoSuchFile) }
        }
    }

    /// Swift ends the app when it turns such a number into a whole one.
    @MainActor @Test func oddNumbersAreNoNumbers() {
        for odd in ["nan", "inf", "-inf", "1e300", "", "ten", Double.nan, Double.infinity, 1e300] as [Any] {
            #expect(Tools.int(odd) == nil, "\(odd)")
        }
        #expect(Tools.int("12.7") == 12 && Tools.int(-3.9) == -3 && Tools.int(NSNumber(value: 7)) == 7)
        #expect(Tools.double("nan") == nil && Tools.double(-Double.infinity) == nil && Tools.double("0.5") == 0.5)
    }

    /// macOS lists only apps with a window for a picture, so a password app without one mustn't stop every look at the screen.
    @Test func onlyPasswordAppsWithAWindowMatterForAPicture() {
        #expect(PasswordApps.onScreen([7, 8], owners: [1, 8, 8]) == [8])
        #expect(PasswordApps.onScreen([7], owners: [1, 2]).isEmpty)
        #expect(PasswordApps.onScreen([7], owners: nil) == [7])   // macOS didn't say, so better none
    }
}

extension SharedAgentTests {
    /// Half a note can say the opposite: "Never email the landlord".
    @MainActor @Test func theOldestNotesGoAsAWhole() async {
        let settings = AppSettings.shared, saved = settings.memory
        defer { settings.memory = saved }
        settings.memory = "- Never email the landlord\n" + String(repeating: "- Likes tea\n", count: Tools.memoryLimit / 12 - 1)
        _ = await Tools.call("remember", ["note": "Uses Google Docs"])
        #expect(settings.memory.hasPrefix("- Likes tea\n") && settings.memory.hasSuffix("- Likes tea\n- Uses Google Docs\n"))
        #expect(settings.memory.count <= Tools.memoryLimit)
    }

    /// What Claude writes down it knows already. What is cleared in Settings it has to forget at once.
    @MainActor @Test func claudeForgetsWhatIsClearedInSettings() async throws {
        let agent = Agent.shared, settings = AppSettings.shared, (path, memory) = (settings.claudePath, settings.memory)
        let starts = FileManager.default.temporaryDirectory.appendingPathComponent("starts-\(UUID().uuidString)")
        let claude = try makeClaude("printf '%s\\n' \"$*\" > '\(starts.path)'\nexec cat > /dev/null")
        agent.interrupt()
        defer {
            agent.interrupt(); Agent.clearHistory()
            (settings.claudePath, settings.memory) = (path, memory)
            for file in [claude, starts] { try? FileManager.default.removeItem(at: file) }
        }
        func told() -> String { (try? String(contentsOf: starts, encoding: .utf8)) ?? "" }
        (settings.claudePath, settings.memory) = (claude.path, "- Likes tea\n")
        agent.prewarm()
        #expect(await AppControl.waitUntil(5) { told().contains("Likes tea") })

        let turn = agent.turn
        _ = await Tools.call("remember", ["note": "Uses Google Docs"])
        agent.restartWhenIdle()
        #expect(agent.turn == turn, "Its own note made it start again")

        settings.memory = ""
        agent.restartWhenIdle()
        #expect(agent.turn != turn)
        #expect(await AppControl.waitUntil(5) { !told().isEmpty && !told().contains("Likes tea") && !told().contains("Google Docs") })
    }
}
