import Foundation
import Testing
@testable import Aurafall

@Test func quickRouteOnlyTakesWholeSimpleRequests() {
    let apps = ["safari": "Safari", "notes": "Notes", "visual studio code": "Visual Studio Code"]
    func route(_ s: String) -> QuickRoute? { QuickRoute.parse(s) { apps[$0.lowercased()] } }
    #expect(route("Open Safari.") == .openApp("Safari"))
    #expect(route("please switch to the notes app") == .openApp("Notes"))
    #expect(route("launch Visual Studio Code") == .openApp("Visual Studio Code"))
    #expect(route("Hey Aura Fall, open Safari") == .openApp("Safari"))
    #expect(route("aurafall open Safari") == .openApp("Safari"))
    #expect(route("go to github.com/openai") == .openURL(URL(string: "https://github.com/openai")!))
    for s in ["open notes and write a list", "open report.pdf", "open the second link", "how do I open Safari?", "don't open Safari"] {
        #expect(route(s) == nil, "\(s)")
    }
}

@Test func quickRouteHearsSentient() {
    func route(_ s: String) -> QuickRoute? { QuickRoute.parse(s) { _ in nil } }
    #expect(route("Ask Sentient to clean up my inbox") == .askSentient("clean up my inbox"))
    #expect(route("use os sentinal to plan my week") == .askSentient("plan my week"))
    #expect(route("Sentient OS: summarize this") == .askSentient("summarize this"))
    #expect(route("open sentient") == .openApp(Sentient.appName))
    #expect(route("Sentient is crashing, why?") == nil)
}

@MainActor @Test func agentRequestsAreChecked() throws {
    #expect(throws: ToolError.self) { try AgentJobs.validated(["agent": "claude"]) }
    #expect(throws: ToolError.self) { try AgentJobs.validated(["agent": "bash", "task": "x"]) }
    for broad in ["~", "/", "/Users", "/no/such/folder"] {
        #expect(throws: ToolError.self) { try AgentJobs.validated(["task": "x", "folder": broad]) }
    }
    #expect(try AgentJobs.validated(["task": "x"]).folder == nil)
    #expect(try AgentJobs.validated(["task": "x", "folder": "/tmp"]).folder?.lastPathComponent == "tmp")
    let a = URL(fileURLWithPath: "/p/app"), inner = URL(fileURLWithPath: "/p/app/src"), sibling = URL(fileURLWithPath: "/p/app2")
    #expect(AgentJobs.overlaps(a, inner) && AgentJobs.overlaps(inner, a) && !AgentJobs.overlaps(a, sibling))
}

@Test func chatAgentsCannotTouchFiles() {
    let chat = AgentJob(id: 1, kind: .claude, task: "--dangerously-skip-permissions", folder: nil)
    #expect(chat.arguments[chat.arguments.firstIndex(of: "--tools")! + 1] == "")
    #expect(!chat.arguments.contains(chat.task))
    #expect(AgentJob(id: 2, kind: .codex, task: "x", folder: nil).arguments.contains("read-only"))
}

@MainActor @Test func appNamesNeedAClearMatch() {
    let names = ["Google Chrome", "Microsoft Word", "Visual Studio Code", "System Settings", "Mail", "Foo Notes", "GitHub Desktop", "Screen Time", "System Information"]
    for (said, app) in ["chrome": "Google Chrome", "word": "Microsoft Word", "code": "Visual Studio Code", "settings": "System Settings", "mail": "Mail", "screen time": "Screen Time"] {
        #expect(AppControl.bestName(said, among: names) == app)
    }
    // "Show me the desktop" is about something else than GitHub Desktop.
    for said in ["a", "", "notes", "desktop", "time", "information"] { #expect(AppControl.bestName(said, among: names) == nil, "\(said)") }
    #expect(AppControl.installedName("control center") == nil && AppControl.installedName("finder") == "Finder")
}

/// Real Aurafall → real Claude and Codex, side by side. Opt-in: AURAFALL_E2E=1 swift test --filter e2eAgents
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eAgentsCodeAndChatTogether() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("aurafall-e2e-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let cart = root.appendingPathComponent("cart"), site = root.appendingPathComponent("site")
    for dir in [cart, site] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    try "def total(items, discount=0):\n    return sum(i['price'] for i in items) - discount\n"
        .write(to: cart.appendingPathComponent("cart.py"), atomically: true, encoding: .utf8)
    let tests = """
    import unittest
    from cart import total
    class T(unittest.TestCase):
        def test_quantity(self): self.assertEqual(total([{'price': 5, 'qty': 3}]), 15)
        def test_percent_discount(self): self.assertEqual(total([{'price': 50, 'qty': 2}], discount=10), 90)
        def test_never_negative(self): self.assertEqual(total([{'price': 1, 'qty': 1}], discount=200), 0)
    if __name__ == '__main__': unittest.main()

    """
    try tests.write(to: cart.appendingPathComponent("test_cart.py"), atomically: true, encoding: .utf8)
    try "<!doctype html><html><head><title>Shop</title></head><body><h1>Shop</h1></body></html>"
        .write(to: site.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)

    let settings = AppSettings.shared, session = Session.shared
    let savedConfirm = settings.confirmSeconds
    settings.confirmSeconds = 0.1
    defer { settings.confirmSeconds = savedConfirm }
    Agent.sharesScreen = false
    try MCPServer.shared.start()
    Agent.shared.prewarm()
    try await Task.sleep(for: .seconds(4))
    let start = Date()
    func at() -> String { String(format: "%.1fs", Date().timeIntervalSince(start)) }
    session.submit("""
    Do these at the same time: have Claude make the tests in \(cart.path) pass (discount is a percentage; don't change the tests), \
    have Codex add a dark mode toggle button to the page in \(site.path), and ask both Claude and Codex as plain questions whether \
    a small shop should start with SQLite or Postgres. When all are done, tell me in one sentence what the two answers recommend.
    """)
    var seen: [Int: AgentJob.State] = [:]
    while session.isWorking, Date().timeIntervalSince(start) < 240 {
        for job in AgentJobs.shared.jobs where seen[job.id] != job.state {
            seen[job.id] = job.state
            print("E2E \(at()) #\(job.id) \(job.name) \(job.folder?.lastPathComponent ?? "chat"): \(job.state)")
        }
        try await Task.sleep(for: .milliseconds(100))
    }
    print("E2E \(at()) finished: \(session.reply ?? "nil")")
    for job in AgentJobs.shared.jobs { print("E2E result #\(job.id): \(job.result.prefix(300))") }
    #expect(AgentJobs.shared.jobs.count == 4 && AgentJobs.shared.jobs.allSatisfy { $0.state == .done })

    #expect(try String(contentsOf: cart.appendingPathComponent("test_cart.py"), encoding: .utf8) == tests)
    let check = Process()
    check.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    check.arguments = ["test_cart.py"]
    check.currentDirectoryURL = cart
    try check.run(); check.waitUntilExit()
    #expect(check.terminationStatus == 0)
    let page = try String(contentsOf: site.appendingPathComponent("index.html"), encoding: .utf8).lowercased()
    print("E2E page: \(page.count) chars")
    #expect(page.contains("<button") && page.contains("dark"))
    Agent.shared.interrupt()
}

@Test func everydaySpokenCommandsAreInstant() {
    let apps = ["chrome": "Google Chrome", "orca": "Orca", "notes": "Notes", "google chrome": "Google Chrome"]
    func route(_ s: String, inBrowser: Bool = true) -> QuickRoute? { QuickRoute.parse(s, inBrowser: inBrowser) { apps[$0.lowercased()] } }
    let page = ComputerControl.pageScroll, edge = ComputerControl.edgeScroll
    let expected: [(String, QuickRoute)] = [
        ("Can you go to Chrome?", .openApp("Google Chrome")), ("Um, could you please open Notes for me?", .openApp("Notes")),
        ("Okay, go back to Orca.", .openApp("Orca")), ("I want you to pull up Notes now.", .openApp("Notes")),
        ("Scroll down.", .scroll(page)), ("can you scroll up a little bit", .scroll(-page / 2)), ("scroll down a bit", .scroll(page / 2)), ("page down", .scroll(page)), ("Go to the bottom.", .scroll(edge)),
        ("scroll all the way up to the top", .scroll(-edge)), ("Go to the other tab.", .press("ctrl+tab", done: "Next tab.")),
        ("go back", .press("cmd+[", done: "Went back.")), ("Go to the other window for Chrome", .otherWindow(app: "Google Chrome")),
        ("switch to the other Chrome window", .otherWindow(app: "Google Chrome")), ("Go to the other window", .otherWindow(app: nil)),
        ("Open YouTube", .openURL(URL(string: "https://www.youtube.com")!)),
        ("search google for cats & dogs", .openURL(URL(string: "https://www.google.com/search?q=cats%20%26%20dogs")!)),
    ]
    for (text, want) in expected { #expect(route(text) == want, "\(text)") }
    let inputs: [(String, QuickRoute)] = [
        ("zoom in", .press("cmd+=", done: "Zoomed in.")), ("Undo that.", .press("cmd+z", done: "Undid that.")), ("Undo that,", .press("cmd+z", done: "Undid that.")),
        ("Press Command Shift T", .press("command+shift+t", done: "Pressed command+shift+t.")), ("hit enter", .press("enter", done: "Pressed enter.")),
        ("press cmd+l please", .press("cmd+l", done: "Pressed cmd+l.")), ("double click", .clickHere(.left, count: 2)),
        ("Right-click here.", .clickHere(.right, count: 1)), ("click", .clickHere(.left, count: 1)),
        ("type hello world", .type("hello world")), ("type \"see you at 5, ok\"", .type("see you at 5, ok")), ("find on this page", .press("cmd+f", done: "Opened find.")),
        ("close this tab", .press("cmd+w", done: "Closed the tab.")), ("Close tab.", .press("cmd+w", done: "Closed the tab.")), ("paste it here", .press("cmd+v", done: "Pasted.")), ("Paste.", .press("cmd+v", done: "Pasted.")),
        ("Minimize this window, please", .window(.minimized, app: nil)), ("make this window full screen", .window(.fullScreen, app: nil)),
        ("put Chrome on the left side of the screen", .window(.left, app: "Google Chrome")), ("move this window to the right", .window(.right, app: nil)),
        ("search YouTube for C++ & jazz", .openURL(URL(string: "https://www.youtube.com/results?search_query=C%2B%2B%20%26%20jazz")!)),
        ("look up lofi beats on YouTube", .openURL(URL(string: "https://www.youtube.com/results?search_query=lofi%20beats")!)),
    ]
    for (text, want) in inputs { #expect(route(text) == want, "\(text)") }
    for text in ["press play", "press s", "press the blue button", "click the blue button", "type a reply to Anna", "type hello in the search box",
                 "type my address", "find the cheapest flight", "again", "a little more", "undo the last three changes"] {
        #expect(route(text) == nil, "\(text)")
    }
    func after(_ s: String) -> QuickRoute? { QuickRoute.parse(s, lastScroll: -page) { _ in nil } }
    #expect(after("again") == .scroll(-page) && after("a little more") == .scroll(-page / 2) && after("more tea") == nil)
    for text in ["Scroll down the tabs.", "or other window for um", "I don't see it.", "Go to Chrome and open a new tab", "go to the other window for Foo",
                 "search google for cats and open the first one", "scroll down until you see the price", "close all tabs", "close Chrome", "can you", "open the third link"] {
        #expect(route(text) == nil, "\(text)")
    }
    #expect(route("go back", inBrowser: false) == nil)   // ⌘[ changes indentation in editors
    #expect(route("close this tab", inBrowser: false) == nil)
    // On a web page these are about a video or a form, so Claude has a look first.
    for (text, want) in [("Save.", QuickRoute.press("cmd+s", done: "Pressed command S.")), ("save this file", .press("cmd+s", done: "Pressed command S.")), ("full screen", .window(.fullScreen, app: nil)),
                         ("go full screen", .window(.fullScreen, app: nil)), ("exit fullscreen", .window(.notFullScreen, app: nil))] {
        #expect(route(text, inBrowser: false) == want && route(text) == nil, "\(text)")
    }
    for text in ["save that", "save it as a PDF", "save my work", "paste it into Claude", "paste the link", "minimize the cost", "put it on the left", "move the button to the right",
                 "put Foo on the left", "search YouTube for cats and play the first one", "play lofi on YouTube"] {
        #expect(route(text, inBrowser: false) == nil, "\(text)")
    }
}

@MainActor @Test func pausesFitTheSentence() {
    #expect(Voice.pause(after: "Go to Chrome", instant: true) < 0.5 && Voice.pause(after: "Go to Chrome,", instant: true) > 1)
    #expect(Voice.pause(after: "summarize this page.", instant: false) == 1.1)
    for text in ["ask ChatGPT what this means", "tell Claude Code yes", "tell Claude yes", "message Maya that I'm late", "open Notes", "undo that"] { #expect(Voice.pause(after: text, instant: false) == 1.1, "\(text)") }
    for text in ["or other window for um", "open Notes and", "write an email to...", "Ask ChatGPT.", "Okay, tell Claude Code", "Tell Claude Code 2.", "Tell Claude Cog too.", "Open Cursor and ask Claude", "Commit it with the message", "Make a branch called"] { #expect(Voice.pause(after: text, instant: false) > 1.5) }
}

@MainActor @Test func otherWindowCyclesAndIsDescribed() {
    func window(_ id: Int, _ title: String, _ onScreen: Bool = true) -> AppControl.WindowInfo {
        .init(id: id, pid: 1, app: "Chrome", title: title, frame: .zero, onScreen: onScreen)
    }
    let windows = [window(5, "A"), window(9, "B", false)]
    #expect(AppControl.next(after: 5, in: windows)?.id == 9)
    #expect(AppControl.next(after: 9, in: windows)?.id == 5)
    #expect(AppControl.next(after: 5, in: [window(5, "A")]) == nil)
    #expect(AppControl.describe(windows) == "Windows here, front to back: Chrome: \"A\". Minimized or on other Spaces: Chrome: \"B\".")
}

@Test func theAgentAlertDescribesTheTaskAndOmitsItsOutput() {
    let job = AgentJob(id: 1, kind: .codex, task: "Detailed input", folder: nil, state: .done, result: "Verbose result", title: "Run the tests")
    #expect(AgentAlert(job: job).text == "Codex in the background finished the task “Run the tests”.")
    let failed = AgentJob(id: 2, kind: .claude, task: "检查应用\nLong instructions", folder: nil, state: .failed, result: "Private output", language: .zh)
    #expect(AgentAlert(job: failed).text == "后台的 Claude 未能完成任务“检查应用”。")
}

extension SharedAgentTests {
    @MainActor @Test func completedJobsReachOnlyTheStartingPhoneWithoutReplacingTheReply() async throws {
        let scene = try await PhoneScene(voice: true), link = scene.link, jobs = AgentJobs()
        let stub = try makeClaude("input=$(cat); case \"$input\" in fail) exit 1 ;; esac; printf 'agent output'")
        let path = scene.settings.claudePath
        defer {
            scene.settings.claudePath = path
            scene.end()
            try? FileManager.default.removeItem(at: stub)
        }
        scene.settings.claudePath = stub.path
        let owner = try scene.pair("Starting phone", platform: "android"), other = try scene.pair("Other phone", platform: "android")
        let requests = try [
            AgentJobs.validated(["task": "pass", "title": "Check the tests"]),
            AgentJobs.validated(["task": "fail", "title": "Check the build"]),
        ]
        _ = try jobs.start(requests, requestedBy: owner.id, language: .en)
        link.origin = other.id
        scene.session.reply = "Keep the current reply"
        scene.session.phase = .acting("Switching windows")
        #expect(await AppControl.waitUntil(3) { jobs.running.isEmpty })
        #expect(link.state(for: owner.id)["agentAlerts"] == nil)
        jobs.checkCompletions()
        jobs.checkCompletions()

        func alerts(_ token: String) async throws -> [[String: String]] {
            let reply = try await scene.ask("GET", "/v1/state", token)
            return reply.json["agentAlerts"] as? [[String: String]] ?? []
        }
        let pending = try await alerts(owner.token)
        #expect(pending.count == 2)
        let spoken = pending.compactMap { $0["text"] }
        #expect(spoken.contains("Claude in the background finished the task “Check the tests”."))
        #expect(spoken.contains("Claude in the background couldn't finish the task “Check the build”."))
        #expect(scene.session.reply == "Keep the current reply")
        #expect(scene.session.phase == .acting("Switching windows"))
        #expect(link.state(for: owner.id)["agentAlertsReady"] as? Bool == false)
        #expect(try await alerts(other.token).isEmpty)
        scene.session.phase = .idle
        #expect(link.state(for: owner.id)["agentAlertsReady"] as? Bool == true)
        let id = try #require(pending.first?["id"])
        #expect(try await scene.ask("GET", "/v1/speech/\(id)", other.token).status == 404)
        #expect(try await scene.ask("GET", "/v1/speech/\(id)", owner.token).status == 200)

        let ack = try JSONEncoder().encode(["id": id])
        #expect(try await scene.ask("POST", "/v1/agent-alert/ack", other.token, [:], ack).status == 204)
        #expect(try await alerts(owner.token).count == 2)
        for _ in 0..<2 {
            #expect(try await scene.ask("POST", "/v1/agent-alert/ack", owner.token, [:], ack).status == 204)
        }
        #expect(try await alerts(owner.token).count == 1)
        #expect(try await scene.ask("GET", "/v1/speech/\(id)", owner.token).status == 404)
    }

    @MainActor @Test func aFinishedJobIsNewsEverywhere() async throws {
        let scene = try await PhoneScene(voice: true), link = scene.link, session = scene.session
        defer { scene.end() }
        Away.isUserGone = { false }
        let phone = try scene.pair(platform: "ios"), alert = AgentAlert(agent: "Codex", place: .background, title: "Run the tests", language: .en, outcome: .finished)
        // The iPhone and web apps don't know alerts, so it comes as a reply, after the one that is under way.
        #expect(try await scene.say("make a haiku", phone.token).status == 200)
        link.enqueue(alert, for: phone.id)
        try await Task.sleep(for: .milliseconds(400))
        #expect(link.state(for: phone.id)["reply"] is NSNull && link.state(for: phone.id)["agentAlerts"] == nil)
        scene.claudeReplies("Here it is.")
        #expect(link.state(for: phone.id)["reply"] as? String == "Here it is.")
        // Its app is closed and only shows the last reply, so what it has missed goes along, until it has asked.
        #expect(await AppControl.waitUntil(4) { link.state(for: phone.id)["reply"] as? String == "Here it is. " + alert.text })
        #expect(link.state(for: phone.id)["speech"] is String)
        #expect(try await scene.ask("GET", "/v1/state", phone.token).status == 200)
        for expected in [alert.text, alert.text + " " + alert.text] {
            link.enqueue(alert, for: phone.id)
            #expect(await AppControl.waitUntil(4) { link.state(for: phone.id)["reply"] as? String == expected })
        }
        // They have gone on at the Mac: it is told there, in the bar if replies aren't spoken.
        link.origin = nil
        session.reply = nil
        link.enqueue(alert, for: phone.id)
        try await Task.sleep(for: .milliseconds(100))
        AgentJobs.shared.checkCompletions()
        #expect(session.reply == alert.text)
    }
}

@Test func agentDrainsOutputBeforeTheChildReadsItsPrompt() async throws {
    let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "head -c 262144 /dev/zero >&2 && cat"]
    (process.standardInput, process.standardOutput, process.standardError) = (input, output, errors)
    try process.run()
    let limit = Task { try await Task.sleep(for: .seconds(5)); if process.isRunning { process.terminate() } }
    defer { limit.cancel() }
    let prompt = String(repeating: "x", count: 262144)
    let (reply, detail) = await AgentJobs.collect(process, Data(prompt.utf8), input, output, errors)
    #expect(reply == prompt && detail.utf8.count == 262144)
}

/// It stops before it has read its task. The app must live on and show what it printed.
@Test func anAgentThatStopsAtOnceSaysWhy() async throws {
    signal(SIGPIPE, SIG_IGN)   // as the app does when it starts
    let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "echo Not signed in >&2; exit 1"]
    (process.standardInput, process.standardOutput, process.standardError) = (input, output, errors)
    try process.run()
    let (reply, detail) = await AgentJobs.collect(process, Data(count: 262_144), input, output, errors)
    #expect(reply.isEmpty && detail == "Not signed in\n" && process.terminationStatus == 1)
}
