import Foundation
import Testing
@testable import Aurafall

private func entry(_ change: (inout TimingLog.Entry) -> Void = { _ in }) -> TimingLog.Entry {
    var one = TimingLog.Entry(time: Date(timeIntervalSince1970: 1_800_000_000), from: "mac", by: "voice", lang: "en", words: 3, task: "a", model: "sonnet", load: 1)
    one.done = 1_000
    change(&one)
    return one
}

@MainActor @Test func theTimingLogSumsUpWhatHappened() {
    #expect(TimingLog.summary([]) == .init())
    let all = [
        entry { $0.route = "built-in command"; $0.done = 400; $0.accepted = 350 },
        entry { $0.calls = [.init(wait: 600, write: 400), .init(wait: 500, write: nil)]; $0.done = 9_000; $0.waited = 5_000; $0.accepted = 1_100; $0.task = "b" },
        entry { $0.route = "saved routine"; $0.aiTookOver = true; $0.calls = [.init(wait: 100, write: 100)]; $0.done = 6_000; $0.by = "typed" },
        entry { $0.outcome = "stopped"; $0.done = 60_000; $0.task = "" },
    ]
    let sum = TimingLog.summary(all)
    #expect(sum.tasks == 4 && sum.withoutAI == 1 && sum.repeated == 1)
    #expect(sum.untilDone == 4_000 && sum.untilDoneWithoutAI == 400 && sum.untilDoneWithAI == 6_000)   // not the time it waited for a yes
    #expect(sum.untilAccepted == 1_100 && sum.ofAI == 1_500 && sum.aiCalls == 1.5)
}

/// The kinds of quick steps are written down, never what is in them.
@Test func aStepsNameSaysNothingOfItsContents() {
    #expect(QuickRoute.openApp("Notes").name == "openApp" && QuickRoute.scroll(300).name == "scroll")
    #expect(!QuickRoute.openURL(URL(string: "https://example.com/secret")!).name.contains("example"))
}

extension SharedAgentTests {
    /// A log of its own, with a clock the test moves.
    @MainActor private func withLog(_ work: (TimingLog, _ wait: (Int) -> Void) throws -> Void) rethrows {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("timing-\(UUID().uuidString)"), log = TimingLog(file: folder.appendingPathComponent("t.log"), secret: ReactionLog.Secret())
        let session = Session.shared, reply = session.reply
        var time = Date(timeIntervalSince1970: 1_800_000_000)
        (log.now, log.isTested, session.phase, AppSettings.shared.timingLog) = ({ time }, true, .idle, true)
        defer { log.deleteAll(); AppSettings.shared.timingLog = false; (session.phase, session.reply) = (.idle, reply); try? FileManager.default.removeItem(at: folder) }
        try work(log) { time += Double($0) / 1000 }
    }

    @MainActor @Test func eachPartOfARequestIsTimed() throws {
        try withLog { log, wait in
            let session = Session.shared, end = log.now()
            log.asksAI(isJoined: false, isEarly: true)   // during the pause
            wait(300); log.sentToAI(isEarly: true)
            wait(800); log.begin("Message Sam that the budget is late", from: nil, spokenUntil: end)
            session.phase = .thinking
            log.headStartCounts()
            wait(100); log.aiEvent("message_start")
            wait(200)
            let done = log.move("open_url", ["url": "https://www.instagram.com/direct/secret-id"])
            session.phase = .acting("Opening")
            wait(50); log.aiEvent("message_stop")
            wait(250); done(true)
            session.phase = .confirming("Send “the budget is late” to Sam?")
            wait(4_000); session.phase = .acting("Sending")
            wait(100); log.aiEvent("message_start"); wait(100); log.aiEvent("message_stop")
            session.reply = "Sent."
            wait(50); session.phase = .idle
            wait(30); log.reading()()
            log.begin("next", from: nil)   // which writes the one before down
            let one = try #require(log.entries().first)
            #expect(one.time == end && one.by == "voice" && one.from == "mac" && one.words == 7 && one.route == "ai" && one.headStart && !one.aiTookOver)
            #expect(one.accepted == 1_100 && one.firstMove == 1_400 && one.firstWord == 5_900 && one.done == 5_950 && one.firstSound == 5_980)
            #expect(one.calls == [.init(wait: 900, write: 250), .init(wait: 100, write: 100)] && one.moves == [.init(name: "open_url", at: 1_400, ms: 300)])
            #expect(one.questions == 1 && one.waited == 4_000 && one.sites == ["instagram.com"] && one.outcome == "done")
            // Nothing of what was said, asked or opened, neither in the export nor readable in the file.
            let exported = String(decoding: try log.export(), as: UTF8.self), raw = try String(contentsOf: log.file, encoding: .utf8)
            for word in ["Sam", "budget", "Message", "secret-id", "Sent.", one.task] { #expect(!exported.contains(word), "\(word)") }
            #expect(exported.contains("\"T1\"") && exported.contains("instagram.com") && !raw.contains("instagram") && !raw.contains("open_url"))
            #expect(try FileManager.default.attributesOfItem(atPath: log.file.path)[.posixPermissions] as? Int == 0o600)
        }
    }

    @MainActor @Test func whatIsAddedStoppedOrPutRightIsNoted() throws {
        try withLog { log, wait in
            let session = Session.shared
            @MainActor func ask(_ text: String, _ route: String? = nil, _ rest: () -> Void) {
                log.begin(text, from: nil)
                if let route { log.chose(route) }
                session.phase = .thinking
                rest()
                session.phase = .idle
            }
            ask("open notes", "built-in command") { log.move("openApp")(true); wait(200) }
            ask("Open Notes, please!", "saved routine") { log.move("open_app", ["name": "/Volumes/Disk/My diary.txt"])(false); log.asksAI(isJoined: false, isEarly: false); wait(100); log.aiEvent("message_start"); wait(10); log.aiEvent("message_stop"); log.move("open_app", ["name": "Notes"])(true) }
            ask("write a story") { log.begin("make it shorter", from: nil); wait(500) }
            session.phase = .acting("Fixing"); wait(300); session.phase = .idle   // the AI put it right after its reply
            ask("something") { session.phase = .paused }
            ask("fails") { log.move("click")(false) }
            log.begin("never does anything", from: nil)
            log.begin("last", from: nil)
            let all = log.entries()
            #expect(all.map(\.outcome) == ["done", "done", "done", "done", "failed"] && all.map(\.by) == Array(repeating: "typed", count: 5) && all.allSatisfy { $0.accepted == 0 })
            #expect(all[0].task == all[1].task && all[1].task != all[2].task)   // the same request, said a little differently
            #expect(!all[0].aiTookOver && all[1].aiTookOver && all[1].calls == [.init(wait: 100, write: 10)] && all[0].calls.isEmpty)
            #expect(all[1].apps.contains("Notes") && !all[1].apps.contains { $0.contains("diary") })
            #expect(all[2].added == 1 && all[2].corrected && all[2].done == 800 && !all[3].corrected && all[3].tookOver)
        }
    }

    @MainActor @Test func theTimingLogForgetsAndCanBeOff() throws {
        try withLog { log, wait in
            let settings = AppSettings.shared, session = Session.shared
            defer { settings.timingLogDays = 90 }
            @MainActor func ask() { log.begin("open notes", from: nil); session.phase = .thinking; session.phase = .idle; log.close() }
            settings.timingLog = false
            ask(); #expect(log.entries().isEmpty && !FileManager.default.fileExists(atPath: log.file.path))
            settings.timingLog = true
            ask(); ask(); #expect(log.entries().count == 2)
            wait(60 * 24 * 3600 * 1000); ask()
            wait(40 * 24 * 3600 * 1000); log.tidy()
            #expect(log.entries().count == 1)
            settings.timingLogDays = 30; log.tidy(); #expect(log.entries().isEmpty)   // the user keeps less
            ask(); wait(29 * 24 * 3600 * 1000); ask(); #expect(log.entries().count == 2)
            wait(2 * 24 * 3600 * 1000); ask(); #expect(log.entries().count == 2)   // also while the app just goes on running
            log.deleteAll(); ask()
            try (String(contentsOf: log.file, encoding: .utf8) + "damaged\n").write(to: log.file, atomically: true, encoding: .utf8)
            ask(); #expect(log.entries().count == 2)
            log.deleteAll(); #expect(log.entries().isEmpty && !FileManager.default.fileExists(atPath: log.file.path))
        }
    }

    /// The next request begins while the one before is still being closed: each keeps its own answers of the AI.
    @MainActor @Test func requestsCloseTogetherKeepTheirTimes() throws {
        try withLog { log, wait in
            let session = Session.shared
            for n in 1...3 {
                log.asksAI(isJoined: false, isEarly: true)
                wait(100 * n); log.aiEvent("message_start", isEarly: true); wait(50); log.aiEvent("message_stop", isEarly: true)
                log.begin("request \(n)", from: nil)
                session.phase = .thinking
                log.headStartCounts()
                wait(500); session.phase = .idle
                wait(3_000)
            }
            log.close()
            #expect(log.entries().map(\.calls) == [[.init(wait: 100, write: 50)], [.init(wait: 200, write: 50)], [.init(wait: 300, write: 50)]])
        }
    }

    /// A step or a voice that is only done when the next request is there says nothing about that one.
    @MainActor @Test func whatEndsLateIsNotTheNextOnes() throws {
        try withLog { log, wait in
            let session = Session.shared
            log.begin("first", from: nil); session.phase = .thinking
            let step = log.move("click"), sound = log.reading()
            session.phase = .idle
            wait(200)
            log.begin("second", from: nil); session.phase = .thinking
            log.asksAI(isJoined: true, isEarly: false)   // the AI was still looking at what came of the first
            wait(100); let next = log.move("click")
            step(false); sound()
            wait(50); log.aiEvent("message_start"); wait(20); log.aiEvent("message_stop"); next(true)
            session.phase = .idle; wait(400); log.reading()(); log.close()
            let all = log.entries()
            #expect(all.count == 2 && all[0].firstSound == nil && all[0].moves == [.init(name: "click", at: 0)])
            #expect(all[1].firstSound == 570 && all[1].moves == [.init(name: "click", at: 100, ms: 70)] && all[1].calls == [.init(wait: 150, write: 20)] && all[1].outcome == "done")
        }
    }

    /// "Stop" and a yes are no requests. When they were said mustn't count for what is typed next.
    @MainActor @Test func aSpokenStopLeavesNoTimeBehind() {
        let log = TimingLog.shared, session = Session.shared, settings = AppSettings.shared, speaks = settings.speakReplies
        (log.isTested, settings.timingLog, settings.speakReplies, session.phase) = (true, true, false, .idle)
        defer { log.deleteAll(); (log.isTested, settings.timingLog, settings.speakReplies, session.phase, session.reply) = (false, false, speaks, .idle, nil) }
        log.spoke(until: Date() - 90); session.submit("stop")
        #expect(log.current == nil)
        session.submit("98")   // no such shortcut, so nothing happens
        #expect(log.current?.by == "typed" && log.current?.accepted == 0)
        session.phase = .idle   // or it would count as added to this one
        log.spoke(until: Date() - 2); session.submit("98")
        #expect(log.current?.by == "voice" && (2_000...4_000).contains(log.current?.accepted ?? 0))
    }

    @MainActor @Test func aRequestsTimesAreShownInPlainWords() {
        #expect(TimingSettings.parts(entry { $0.accepted = 1_100; $0.firstMove = 1_400; $0.calls = [.init(wait: 900, write: 300), .init(wait: 100, write: nil)]; $0.firstSound = 5_980; $0.waited = 4_000; $0.outcome = "stopped" })
            == ["Understood after 1.1 s", "First step at 1.4 s", "AI asked 2×, 1.3 s", "First sound at 6.0 s", "Waited 4.0 s for you", "Stopped"])
        #expect(TimingSettings.parts(entry { $0.by = "typed"; $0.accepted = 0 }).isEmpty)
        #expect(TimingSettings.way(entry { $0.route = "saved routine" }) == "Saved routine" && TimingSettings.way(entry { ($0.route, $0.aiTookOver) = ("saved routine", true) }) == "The AI had to take over")
    }

    /// Told once, when the first of it can be heard: at a phone, and at the Mac with whichever voice is there.
    @MainActor @Test func theFirstSoundIsNoticed() async {
        var heard = 0
        let script = Script("One. Two.")
        script.onSound = { heard += 1 }
        let speech = PhoneSpeech(script, for: UUID()) { _, part in part([0.1, 0.2]); part([0.3]) }
        _ = await speech.whole()
        #expect(heard == 1)

        let speaker = Speaker.shared, settings = AppSettings.shared, before = (Speaker.volume, settings.speakReplies, Away.isUserGone, settings.quietHours)
        (Speaker.volume, settings.speakReplies, Away.isUserGone, settings.quietHours, PhoneLink.shared.origin) = (0, true, { false }, false, nil)
        defer { speaker.stop(); (Speaker.volume, settings.speakReplies, Away.isUserGone, settings.quietHours) = before }
        let spoken = speaker.begin("Hello there.")
        spoken?.onSound = { heard += 1 }
        spoken?.end()
        #expect(await AppControl.waitUntil(15) { heard == 2 })
    }

    /// The settings read all of it each time they open.
    @MainActor @Test func aFullTimingLogIsReadQuickly() throws {
        try withLog { log, wait in
            let session = Session.shared
            log.begin("one", from: nil); session.phase = .thinking
            for _ in 0..<12 { log.move("click")(true) }
            session.phase = .idle; log.close()
            let line = try String(contentsOf: log.file, encoding: .utf8)
            try String(repeating: line, count: TimingLog.most).write(to: log.file, atomically: true, encoding: .utf8)
            let start = ContinuousClock.now, count = log.entries().count, time = ContinuousClock.now - start
            print("READS\t\(count) in \(time), \(line.utf8.count * count / 1024) KB")
            #expect(count == TimingLog.most && time < .seconds(5))
        }
    }

    /// The real Claude on a pretend Mac, all the way through the app. Opt-in: AURAFALL_E2E=1 swift test --filter e2eTimingLog
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1")) func e2eTimingLog() async throws {
        let log = TimingLog.shared, session = Session.shared, settings = AppSettings.shared, mac = PretendMac(), speaks = settings.speakReplies
        Tools.standIn = { await mac.run($0, $1) }
        (log.isTested, settings.speakReplies, settings.timingLog) = (true, false, true)
        if MCPServer.shared.port == 0 { try MCPServer.shared.start() }
        Agent.shared.interrupt(); Agent.clearHistory(); Routine.forgetAll()
        (session.phase, session.reply, session.transcript) = (.idle, nil, [])
        Agent.shared.prewarm(); await AppControl.waitUntil(60) { !Agent.shared.warming }
        defer { Agent.shared.interrupt(); Routine.forgetAll(); Agent.clearHistory(); log.deleteAll(); (Tools.standIn, log.isTested, settings.speakReplies, settings.timingLog, session.phase) = (nil, false, speaks, false, .idle) }
        for text in ["In Notes, write a new note that says buy milk", "What is 17 times 23? Just tell me."] {
            let end = Date()
            session.startEarly(text)
            try await Task.sleep(for: .seconds(1.1))
            log.spoke(until: end)
            session.submit(text)
            #expect(await AppControl.waitUntil(45) { !session.isWorking && !Agent.shared.isChecking && !Agent.shared.isAtWork })
            log.close()
        }
        print(String(decoding: try log.export(), as: UTF8.self))
        let all = log.entries()
        try #require(all.count == 2)
        #expect(all.allSatisfy { !$0.calls.isEmpty && $0.route == "ai" && $0.headStart && (1_100...1_300).contains($0.accepted) && $0.outcome == "done" && $0.done! > $0.accepted })
        #expect(mac.notes.contains { $0.contains("milk") } && all[0].moves.contains { $0.name == "type_text" } && all[0].firstMove! > all[0].accepted && all[1].firstMove == nil)
        #expect(all.allSatisfy { one in one.calls[0].wait > 100 && one.calls.allSatisfy { ($0.write ?? 0) > 0 } && one.calls.reduce(0) { $0 + $1.wait + $1.write! } < one.done! + 5_000 })
    }
}
