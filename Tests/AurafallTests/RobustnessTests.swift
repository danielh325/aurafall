import AppKit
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

    /// Orca can be stuck, and whoever waits for it would wait for ever.
    @Test func aStuckOrcaIsGivenUp() async throws {
        let orca = try makeClaude("exec sleep 60"), chats = await OrcaChats.shared, started = ContinuousClock.now
        defer { try? FileManager.default.removeItem(at: orca) }
        await #expect(throws: ToolError.self) { let _: OrcaChats.Sent = try await chats.run(["agent", "list"], by: orca.path, within: .milliseconds(300)) }
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func helpersOfPasswordAppsCountToo() {
        for id in ["com.apple.Passwords", "com.apple.Passwords.MenuBarExtra", "com.1password.1password", "in.sinew.Enpass-Desktop", "com.markmcguill.strongbox.mac"] { #expect(PasswordApps.matches(id), "\(id)") }
        for id in [nil, "", "com.apple", "com.apple.Safari", "com.apple.passwordsomething"] { #expect(!PasswordApps.matches(id), "\(id ?? "nil")") }
    }

    /// "Calendar" isn't Notion Calendar, even if only that one is running.
    @MainActor @Test func anAppIsTheOneThatWasNamed() {
        let running: [(name: String?, file: String?)] = [("Notion Calendar", "Notion Calendar"), ("Adobe Photoshop 2026", "Adobe Photoshop 2026"), ("Kalender", "Calendar")]
        #expect(AppControl.inexact("calendar", among: Array(running.prefix(2)), installed: "Calendar") == nil)
        #expect(AppControl.inexact("calendar", among: running, installed: "Calendar") == 2)   // macOS may show it under another name
        #expect(AppControl.inexact("photoshop", among: running, installed: nil) == 1)
        #expect(AppControl.inexact("figma", among: running, installed: nil) == nil)
    }

    /// Otherwise the words and Return would go to the app in front, and a chat would send them.
    @MainActor @Test func nothingIsTypedUntilTheSearchIsOpen() async throws {
        var pressed: [String] = [], panels: [String?] = []
        func open(_ seen: [String?], isShowing: Bool = false) async throws {
            (pressed, panels) = ([], seen)
            try await PowerTools.openSearch(press: { pressed.append($0) }, panel: { panels.count > 1 ? panels.removeFirst() : panels[0] }, isShowing: { isShowing }, patience: .milliseconds(200))
        }
        try await open([nil, nil, "com.apple.Spotlight"])
        #expect(pressed == ["cmd+space"] && panels.count == 1)   // waited for it
        try await open(["com.apple.Spotlight"])
        #expect(pressed == ["cmd+a"])   // still open, and ⌘Space would close it
        try await open([nil, "com.example.launcher"])   // some use another app for this
        #expect(pressed == ["cmd+space"])
        try await open([nil], isShowing: true)   // can't be read, but it is on the screen
        await #expect(throws: ToolError.self) { try await open([nil]) }
    }

    /// Clicks are aimed by a picture without the app's own windows, so they have to go through every one in the way, not only the bar.
    @MainActor @Test func clicksGoThroughTheAppsOwnWindows() async {
        final class Window: NSWindow { override var isVisible: Bool { true } }   // without showing any
        _ = NSApplication.shared
        let height = NSScreen.screens.first?.frame.height ?? 0
        let windows = [0, 50, 500].map { Window(contentRect: CGRect(x: $0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false) }
        await BarController.shared.stepAside(from: WindowLayout.topLeft(windows[0].frame, primaryHeight: height), for: 0.3)
        #expect(windows.map(\.ignoresMouseEvents) == [true, true, false])
        #expect(await AppControl.waitUntil(3) { windows.allSatisfy { !$0.ignoresMouseEvents } })
    }

    /// macOS takes 20 UTF-16 units with each key and drops the rest. Some emoji have eleven.
    @Test func longEmojiAreTypedInFull() throws {
        for text in ["plain letters that go on for a while", String(repeating: "🎉", count: 30), "0123456789🎉🎉🎉🎉🎉🎉", String(repeating: "👩‍👩‍👧‍👦", count: 3) + "a", "e" + String(repeating: "\u{301}", count: 40)] {
            var rest = Substring(text), packets: [Substring] = []
            while !rest.isEmpty {
                let next = ComputerControl.packet(rest)
                try #require(!next.isEmpty)
                packets.append(next)
                rest = rest.dropFirst(next.count)
            }
            #expect(packets.joined() == text && packets.allSatisfy { $0.utf16.count <= 20 || $0.count == 1 }, "\(text)")
        }
    }

    /// A page with a dialog open answers nothing, and AppleScript alone would wait two minutes, with the whole app standing still.
    @Test func aBrowserThatDoesntAnswerIsGivenUp() {
        for script in [BrowserScript.openPage(.chrome), BrowserScript.listTabs(.safari), BrowserScript.navigate(.arc, url: "https://example.com", newTab: true), BrowserScript.runJS(.edge, "1")] {
            #expect(script.hasPrefix("with timeout of ") && script.hasSuffix("\nend timeout"), "\(script)")
        }
        #expect(BrowserScript.explain("AppleEvent timed out.", number: -1712, browser: .chrome).contains("dialog"))
    }
}

extension SharedAgentTests {
    /// What was said before a stop isn't done, even if writing it down takes until after it.
    @MainActor @Test func aStopAlsoCountsForWhatIsStillWrittenDown() async throws {
        let scene = try await PhoneScene(), phone = try scene.pair(), wav = Wave.encode([Float](repeating: 0.1, count: 16_000), rate: 16_000)
        defer { scene.end() }
        var isWriting = false
        scene.link.words = { _, _ in
            isWriting = true
            try await Task.sleep(for: .milliseconds(500))
            return ("make a haiku", .off)
        }
        let said = Task { try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString, "Content-Type": "audio/wav"], wav).json["status"] as? String }
        #expect(await AppControl.waitUntil(3) { isWriting })
        _ = try await scene.ask("POST", "/v1/stop", phone.token)
        #expect(try await said.value == "stopped")
        #expect(!scene.requests.contains("You: make a haiku"))
    }

    /// Settings promises it: "what it asked for stops".
    @MainActor @Test func removingAPhoneEndsWhatItAskedFor() async throws {
        let scene = try await PhoneScene(), jobs = AgentJobs.shared, scheduler = TaskScheduler.shared, hands = scheduler.hands
        let claude = try makeClaude("exec sleep 60"), phone = try scene.pair(), other = try scene.pair("Other")
        defer {
            jobs.jobs.forEach { jobs.dismiss($0.id) }
            scheduler.tasks.forEach { scheduler.remove($0.id) }
            scheduler.hands = hands
            scene.end()
            try? FileManager.default.removeItem(at: claude)
        }
        scene.settings.claudePath = claude.path
        scheduler.hands.holdAwake = { _ in }
        var task = ScheduledTask(id: 0, trigger: .at(Date() + 600), action: "Open the film", giveUp: Date() + 900), started: [(job: Int, task: Int)] = []
        for owner in [phone.id, other.id] {
            task.phone = owner
            let job = try #require(try jobs.start([AgentJobs.validated(["task": "wait"])], requestedBy: owner, language: .en).first)
            started.append((job.id, try scheduler.add(task).id))
        }
        scene.link.remove(phone.id)
        #expect(jobs.running.map(\.id) == [started[1].job])
        #expect(started.map { ids in scheduler.tasks.first { $0.id == ids.task }?.state } == [.stopped, .waiting])
    }

    /// "Hello\n" is to be sent, so its Return goes on its own, after the words were looked at. In other apps it is only text.
    @MainActor @Test func aMessageIsSentByAReturnOfItsOwn() async {
        var app = "com.tinyspeck.slackmacgap", done: [String] = []
        Tools.standIn = { name, args in
            if name == "front_app" { return ToolResult(text: app) }
            done.append("\(name) \(args["text"] ?? args["keys"] ?? "")")
            return ToolResult(text: "Done.")
        }
        defer { Tools.standIn = nil; Tools.lastTyped = nil }
        _ = await Tools.call("type_text", ["text": "Hello\n"])
        #expect(done == ["type_text Hello", "press_keys return"])
        done = []
        _ = await Tools.call("type_text", ["text": "Hello\nHow are you?\n"])
        #expect(done == ["type_text Hello", "press_keys shift+return", "type_text How are you?", "press_keys return"])
        (app, done) = ("com.apple.Notes", [])
        _ = await Tools.call("type_text", ["text": "Hello\n"])
        #expect(done == ["type_text Hello\n"])
    }

    /// Its answer is read out if the user asked for something meanwhile. A task that starts by itself isn't that.
    @MainActor @Test func aTaskThatStartsByItselfWasntAskedFor() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        scene.session.submit("make a haiku")
        #expect(scene.session.hasAskedMeanwhile)
        scene.session.begin("Open the film", note: "", for: nil)
        #expect(!scene.session.hasAskedMeanwhile)
    }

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
