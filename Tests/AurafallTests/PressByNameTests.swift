import AVFoundation
import Testing
@testable import Aurafall

private typealias Thing = PressWhenShown.Thing

private func thing(_ name: String, _ id: Int, x: CGFloat = 100, y: CGFloat = 300, width: CGFloat = 80, role: String = "AXButton", value: String = "", enabled: Bool = true, layer: String? = nil) -> Thing {
    Thing(info: UIElementInfo(role: role, name: name, value: value, frame: CGRect(x: x, y: y, width: width, height: 24), enabled: enabled, layer: layer), id: id)
}
private func words(_ text: String, _ id: Int, x: CGFloat = 110, y: CGFloat = 40) -> Thing { thing("", id, x: x, y: y, width: 60, role: "AXStaticText", value: text) }
private func row(_ id: Int, y: CGFloat, enabled: Bool = true) -> Thing { thing("", id, y: y, width: 300, role: "AXRow", enabled: enabled) }

@MainActor struct PressByNameTests {
    @Test func knowsWhatIsNamed() {
        for (said, name) in [("Click Save.", "Save"), ("press the save button", "save button"), ("Hit Log in, please", "Log in"), ("tap on Settings", "Settings"), ("click Not now", "Not now"),
                             ("Please click on the Inbox tab for me", "Inbox tab")] {
            #expect(QuickRoute.named(said) == name, "\(said)")
        }
        for said in ["click", "click a", "clicking is fun", "save it", "don't click save", "what happens if I click save", "push the code"] { #expect(QuickRoute.named(said) == nil, "\(said)") }
        // It takes a look at the window, so it is no quick command of its own.
        #expect(QuickRoute.chain("click save", inBrowser: false, appNamed: { _ in nil }) == nil)
    }

    @Test func pressesOnlyWhatCannotBeMistaken() {
        let page = [thing("Save", 1), thing("Save As…", 2, x: 200), thing("Login", 3, x: 300), thing("Inbox (3)", 4, y: 60, role: "AXLink"), thing("Terms & Conditions", 5, y: 90, role: "AXLink"),
                    thing("Wi-Fi", 6, y: 120, role: "AXCheckBox"), thing("Back", 7, y: 150), thing("Back", 8, y: 500), thing("Print", 9, y: 180, enabled: false), thing("Send", 10, y: 210), thing("Delete file", 11, y: 240),
                    words("Help", 12), row(13, y: 400), words("Downloads", 14, y: 402), row(15, y: 430, enabled: false), words("Movies", 16, y: 432), thing("Next", 17, y: 460), thing("New", 18, y: 540), thing("Confirm booking", 19, y: 570)]
        func id(_ said: String, _ things: [Thing]) -> Int? { PressByName.thing(called: said, in: things)?.id.base as? Int }
        for (said, wanted) in [("save", 1), ("Save button", 1), ("save now", 1), ("save as", 2), ("log in", 3), ("inbox", 4), ("Inbox tab", 4), ("terms and conditions", 5), ("wifi", 6), ("Downloads", 14), ("new button", 18)] {
            #expect(id(said, page) == wanted, "\(said)")
        }
        // Two of them, one that is off, what may send or delete or stands near that, mere words, and what only describes something.
        for said in ["back", "print", "send", "delete file", "confirm booking", "next", "help", "movies", "cancel", "sav", "first link", "it", "red button", "next tab", "new link", "button", ""] { #expect(id(said, page) == nil, "\(said)") }
        // A sheet is meant before what lies behind it.
        #expect(id("save", [thing("Save", 1), thing("Save", 2, y: 340, layer: "sheet")]) == 2)
        #expect(id("next", [thing("Next", 1), words("Step 1 of 3", 2, y: 280)]) == 1)
        // What "OK" does depends on the question.
        #expect(id("okay", [words("Your file is saved.", 1, y: 280), thing("OK", 2)]) == 2 && id("okay", [words("Delete your file?", 1, y: 280), thing("OK", 2)]) == nil)
        // The same words in a list may be meant instead, unless they are the button's own.
        #expect(id("music", [thing("Music", 1), row(2, y: 400), words("Music", 3, y: 402)]) == nil)
        #expect(id("music", [thing("Music", 1), row(2, y: 400), thing("", 3, y: 400, role: "AXTextField", value: "Music")]) == nil)
        #expect(id("music", [row(1, y: 300), thing("Music", 2), words("Music", 3, y: 302)]) == 2)
        // An "s" too many or too few, as speech often comes. A single word has to be right, and there may be only one of that kind.
        #expect(id("new notes", [thing("New Note", 1), thing("Save", 2, y: 340)]) == 1 && id("system setting", [thing("System Settings…", 1)]) == 1)
        #expect(id("downloads", [thing("Download", 1)]) == nil && id("log in", [thing("Logins", 1)]) == nil)
        #expect(id("new notes", [thing("New Note", 1), thing("New Notes", 2, y: 340)]) == nil)
        #expect(id("new notes", [thing("New Note", 1), row(2, y: 400), thing("", 3, y: 400, role: "AXTextField", value: "New Notes")]) == nil)
    }
}

extension SharedAgentTests {
    /// With a pretend window in front: what is pressed at once, and what goes to Claude.
    @MainActor @Test func clickingByNameTakesNoClaude() async throws {
        let scene = try await PhoneScene(), session = scene.session
        var list: [Thing]? = [thing("Save", 1), thing("Save As…", 2, x: 200), thing("Send", 3, x: 300), thing("Archive", 4, x: 400)], app: pid_t = 1, looks = 0, pressed: [AnyHashable] = [], isCovered = false, isStuck = false
        PressByName.window = .init(app: { app }, list: { looks += 1; return list }, shows: { _ in !isCovered }, press: { if isStuck { throw ToolError.invalid("It moved.") }; pressed.append($0.id) })
        defer { PressByName.window = PressByName.front; Routine.forgetAll(); scene.end() }
        /// In another window each time, or the last look would still count.
        func isAtOnce(_ said: String) async -> Bool {
            (app, session.phase) = (app + 1, .idle)
            let before = pressed.count
            session.submit(said)
            #expect(await AppControl.waitUntil(3) { [.idle, .thinking].contains(session.phase) }, "\(said)")
            let isDone = session.phase == .idle
            #expect(pressed.count == before + (isDone ? 1 : 0), "\(said)")
            if !isDone { scene.claudeReplies("Done.") }
            return isDone
        }
        #expect(await isAtOnce("Click Archive.") && pressed == [4] && session.reply == "Clicked.")
        #expect(await isAtOnce("click save") && pressed == [4, 1])
        // "Save As" may follow, so they get the time to say it.
        app += 1
        #expect(!session.isInstant("click save") && session.isInstant("click save as") && session.isInstant("click the save button"))
        // One look for all that is asked during a pause, also if the app answers too late, and none for what names nothing.
        (app, looks) = (app + 1, 0)
        for _ in 0..<5 { #expect(session.isInstant("click archive")) }
        #expect(looks == 1)
        (app, list) = (app + 1, nil)
        for _ in 0..<5 { #expect(!session.isInstant("click archive")) }
        #expect(!session.isInstant("click the first link") && looks == 2)
        list = [thing("Archive", 4), thing("Send", 3, x: 300)]
        // Claude does what may send something, isn't there, is covered or doesn't work.
        #expect(await !isAtOnce("click send"))
        #expect(await !isAtOnce("click print"))
        isCovered = true
        #expect(await !isAtOnce("click archive"))
        (isCovered, isStuck) = (false, true)
        #expect(await !isAtOnce("click archive"))
        isStuck = false
        #expect(await isAtOnce("click archive"))
        // So does it for a phone, whose owner may not see that window. What was taught goes first.
        let phone = try scene.pair(), count = pressed.count
        (app, session.phase) = (app + 1, .idle)
        _ = try await scene.say("click archive", phone.token)
        #expect(session.phase == .thinking && pressed.count == count)
        scene.claudeReplies("Done.")
        #expect(await isAtOnce("click archive"))
        Routine.learn(Routine(request: "click archive", steps: [["tool": "open_app", "args": ["name": "Notes"]]], say: "Here."))
        app += 1
        #expect(session.quickRoutes("click archive") == nil)
    }

    /// Steps that ran count, even without a picture to show for it, as with the lid closed.
    @MainActor @Test func stepsCountWithoutAPicture() async {
        let mac = PretendMac()
        Tools.standIn = { name, args in name == "screenshot" ? ToolResult(text: "No display found", isError: true) : await mac.run(name, args) }
        defer { (Tools.standIn, Tools.lastTyped) = (nil, nil) }
        let done = await Tools.call("do_steps", ["steps": [["tool": "open_app", "args": ["name": "Notes"]], ["tool": "press_keys", "args": ["keys": "cmd+n"]]]])
        #expect(!done.isError && mac.front == "Notes" && done.text.contains("The steps ran") && done.text.contains("No display found"), "\(done.text)")
        let failed = await Tools.call("do_steps", ["steps": [["tool": "open_app", "args": ["name": "No Such App"]]]])
        #expect(failed.isError && !failed.text.contains("The steps ran"), "\(failed.text)")
    }

    /// Names of common buttons, all on one page, spoken in several voices: how many are pressed at once? What isn't goes to Claude, as before.
    /// Opt-in: AURAFALL_E2E=1 swift test --filter e2eButtonNamesAreHeard
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1")) func e2eButtonNamesAreHeard() async throws {
        let names = ["Save", "Save As", "Download", "Downloads", "Upload", "Settings", "New Note", "New Folder", "New Tab", "New Message", "Inbox", "Drafts", "Search", "Edit", "Done", "Reply", "Copy Link", "Show More", "See All", "Learn More",
                     "Dark Mode", "Privacy", "Wi-Fi", "Bluetooth", "Notifications", "Bookmarks", "Pull Requests", "Issues", "Preview", "Filters", "Profile", "Dashboard", "Comments", "Close", "Got It", "Not Now", "Skip", "View Details", "Add to Favorites", "Zoom In"]
        let page = names.enumerated().map { thing($1, $0, y: Double($0) * 40) }
        #expect(await Dictation.shared.load())
        var right = 0, unsure: [String] = [], wrong: [String] = []
        for voice in ["Samantha", "Daniel", "Karen"] {
            for (id, name) in names.enumerated() {
                let text = await Dictation.shared.transcribe(try spoken("click \(name)", by: voice)) ?? ""
                switch QuickRoute.named(text).flatMap({ PressByName.thing(called: $0, in: page) })?.id {
                case AnyHashable(id): right += 1
                case nil: unsure.append("\(name): \(text)")
                default: wrong.append("\(name): \(text)")
                }
            }
        }
        print("HEARD \(right) of \(names.count * 3) pressed at once\nHEARD \(unsure.count) left to Claude: \(unsure)\nHEARD \(wrong.count) wrong: \(wrong)")
        #expect(wrong.isEmpty)
    }

    /// "Click New Note", spoken, in turn at once and by real Claude: how soon after the last word is it pressed?
    /// Opt-in: AURAFALL_E2E=1 swift test --filter e2eClickingByName
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1")) func e2eClickingByName() async throws {
        let locked = Voice.isScreenLocked, session = Session.shared, voice = Voice.shared, agent = Agent.shared, settings = AppSettings.shared
        (Voice.isScreenLocked, settings.speakReplies) = ({ false }, false)
        defer {
            voice.stop(); agent.interrupt(); Agent.clearHistory()
            (Tools.standIn, PressByName.window, settings.speakReplies, Voice.isScreenLocked, session.phase) = (nil, PressByName.front, true, locked, .idle)
        }
        if MCPServer.shared.port == 0 { try MCPServer.shared.start() }
        let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512, (spoken, end) = try audio([("click new note", silence: 0)])
        for isAtOnce in [true, false, true, false, true, false] {
            let mac = PretendMac(), lead = Double.random(in: 0.3...1.2)
            mac.front = "Notes"
            Tools.standIn = { name, args in name == "quick" ? await mac.run("ui_press", ["index": 1]) : await mac.run(name, args) }
            PressByName.window = .init(app: { isAtOnce ? 1 : nil }, list: { [thing("New Note", 1)] }, shows: { _ in true }, press: { _ in })
            agent.interrupt(); Agent.clearHistory(); Routine.forgetAll()
            Agent.record("User: Good morning, it's day \(UUID().uuidString.prefix(8)).")   // or its screenshots would still be in Claude's cache
            (session.phase, session.reply, session.transcript) = (.idle, nil, [])
            agent.prewarm()
            #expect(await AppControl.waitUntil(60) { !agent.warming })
            let cost = settings.usageWeekCost   // without the start of a new conversation
            #expect(await voice.prepare())
            session.micOn = true
            let samples = [Float](repeating: 0, count: Int(lead * 24_000)) + spoken, began = Date()
            var n = 0
            while mac.notes.isEmpty || session.isWorking, Date().timeIntervalSince(began) < lead + end + 40 {
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
                buffer.frameLength = AVAudioFrameCount(frames)
                for i in 0..<frames { buffer.floatChannelData![0][i] = (n * frames + i < samples.count ? samples[n * frames + i] : 0) + Float.random(in: -0.002...0.002) }
                voice.tap.ingest(buffer)
                n += 1
                try await Task.sleep(for: .seconds(max(0.001, Double(n * frames) / 24_000 - Date().timeIntervalSince(began))))
            }
            await AppControl.waitUntil(20) { !agent.isChecking }
            let at = mac.actions.first { ["ui_press", "click", PressWhenShown.toolName].contains($0.name) }?.at.timeIntervalSince(began)
            print("CLICK \(isAtOnce ? "at once" : "Claude ")\t\(at.map { String(format: "%+.2f s", $0 - lead - end) } ?? "never")\t\(mac.notes.count) pressed\t" + String(format: "$%.4f", settings.usageWeekCost - cost),
                  session.transcript.filter { $0.hasPrefix("You:") }, mac.actions.map(\.name))
            #expect(mac.notes.count == 1)
            voice.stop()
        }
    }
}
