import AppKit
import Testing
@testable import Aurafall

private func plan(_ text: String, browser: Bool = true) -> [QuickRoute]? {
    QuickRoute.chain(text, inBrowser: browser) { ["notes": "Notes", "chrome": "Google Chrome"][$0.lowercased()] }
}

@Test func taskEfficiencyBenchmark() {
    let measure = ProcessInfo.processInfo.environment["AURAFALL_MEASURE"] == "1"
    let workloads = [
        ("common", ["scroll down", "next tab", "zoom in", "undo", "go back", "double click"]),
        ("chains", ["open Chrome and next tab", "open Notes then press command n", "scroll down and zoom in"]),
        ("complex", ["open Notes and summarize yesterday", "find the lowest price and compare the reviews"]),
        ("new", ["reopen closed tab", "focus address bar", "select all", "scroll down two pages", "find next"])
    ]
    for (name, texts) in workloads {
        for text in texts { #expect((plan(text) != nil) == (name != "complex"), "\(text)") }
        guard measure else { continue }
        var times = [Double](), hits = 0
        for _ in 0..<10 { for text in texts { _ = plan(text) } }
        for _ in 0..<101 {
            let start = DispatchTime.now().uptimeNanoseconds
            for text in texts where plan(text) != nil { hits += 1 }
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / Double(texts.count) / 1000)
        }
        times.sort()
        print("ROUTES \(name) hits=\(hits / times.count)/\(texts.count) median_us=\(times[50]) p95_us=\(times[95])")
    }
}

@Test(arguments: ["focus address bar", "focus the address bar", "reopen closed tab", "reopen the last closed tab",
                  "find next", "find previous", "reset zoom", "open a new window", "next tab", "previous tab"])
func taskBrowserContext(_ command: String) throws {
    let routes = try #require(plan("Could you " + command.uppercased() + " please?"))
    guard case .press(let keys, _) = routes.first else { Issue.record("Missing shortcut"); return }
    let parts = keys.split(separator: "+").map(String.init)
    #expect(parts.dropLast().allSatisfy { KeyCodes.modifier($0) != nil })
    #expect(KeyCodes.code(for: parts.last!) != nil)
    #expect(plan(command, browser: false) == nil)
    #expect(plan("open Notes and " + command) == nil)
    #expect(plan("open Chrome and " + command, browser: false) == [.openApp("Google Chrome")] + routes)
}

@Test(arguments: ["scroll down 0 pages", "scroll up 99999 pages", "scroll down two pages if ready",
                  "don't select all", "copy selection to another document", "reset zoom unless editing",
                  "focus address bar and send an email", "open Notes and delete everything", "find next invoice",
                  "type \"unfinished and press enter", "select all and then", "reopen closed tab and buy it"])
func taskNoPartialExecution(_ request: String) {
    #expect(plan(request) == nil)
}

@Test func taskScrollDistances() {
    for (index, word) in ["two", "three", "four", "five"].enumerated() {
        for n in [word, String(index + 2)] {
            let amount = ComputerControl.pageScroll * (index + 2)
            #expect(plan("scroll up \(n) pages") == [.scroll(-amount)])
            #expect(plan("scroll down \(n) pages") == [.scroll(amount)])
        }
    }
}

@Test func taskLiteralAndApproval() throws {
    let text = "猫, 🪂 and then press enter; go back"
    #expect(plan("type “\(text)” and type \"OK\"") == [.type(text), .type("OK")])
    let steps = try #require(plan("type \"first\nsecond\" then press command return"))
    #expect(steps.count == 2)
    #expect(steps.allSatisfy { $0.needsYes(.en) != nil && $0.needsYes(.zh) != nil })
    #expect(plan("search google for C++ & Swift") == [.openURL(URL(string: "https://www.google.com/search?q=C%2B%2B%20%26%20Swift")!)])
}

@Test func taskStreamingBoundaries() {
    let step = #"{"tool":"type_text","args":{"text":"文 } [ \"🪂\"","path":["a", "b"]}}"#
    let json = #"{"say":"[steps]","steps":["# + step + "," + step + "]}"
    for cut in json.indices {
        var reader = StepReader()
        let steps = reader.read(String(json[..<cut])) + reader.read(String(json[cut...]))
        #expect(steps.compactMap { ($0["args"] as? [String: Any])?["text"] as? String } == Array(repeating: "文 } [ \"🪂\"", count: 2))
    }
    for header in [#"{"other":["#, #"{"steps":[null,"#, #"{"steps":[{bad},"#, #"{"steps":[["#, #"{"nested":{"steps":["#] {
        var reader = StepReader()
        #expect(reader.read(header + step + "]}").isEmpty)
    }
    var reader = StepReader()
    #expect(reader.read(#"{"steps":["# + step + "," + step.dropLast()).count == 1)
}

@Test func taskControlReuse() {
    let mapping = ScreenMapping(displayBounds: CGRect(x: -900, y: 0, width: 900, height: 700), imageSize: CGSize(width: 450, height: 350))
    let rows = (0..<60).map { i in
        (info: UIElementInfo(role: "AXButton", name: "Choose item \(i)", value: "",
            frame: CGRect(x: -880, y: i * 10, width: 90, height: 10), enabled: true, layer: nil), element: i)
    }
    var book = ElementBook<Int>()
    let first = book.add(rows)
    let listing = ElementListing(app: "Store", title: "Cart", mapping: mapping, truncated: false, first: first, count: rows.count)
    func same(_ items: [(info: UIElementInfo, element: Int)], app: String = "Store", title: String = "Cart",
              screen: ScreenMapping? = nil, capped: Bool = false) -> Bool {
        listing.matches(items, in: book, app: app, title: title, mapping: screen ?? mapping, truncated: capped, same: ==)
    }
    #expect(same(rows))
    #expect(!same(rows, title: "Checkout"))
    #expect(!same(rows, app: "Other"))
    #expect(!same(rows, capped: true))
    var moved = mapping
    moved.displayBounds.origin.x = 0
    #expect(!same(rows, screen: moved))
    moved = mapping
    moved.imageSize.width *= 2
    #expect(!same(rows, screen: moved))
    #expect(!same(Array(rows.dropLast())))
    for edit: (inout UIElementInfo) -> Void in [
        { $0.name = "Replacement" }, { $0.enabled = false }, { $0.value = "1" },
        { $0.layer = "menu" }, { $0.role = "AXLink" }, { $0.frame?.origin.x += 1 }
    ] {
        var changed = rows
        edit(&changed[59].info)
        #expect(!same(changed))
    }
    var changed = rows
    changed[0].element = 999
    #expect(!same(changed))
    for _ in 0..<17 { _ = book.add(rows) }
    #expect(!same(rows))
    let body = UIElementOrdering.render(rows.map(\.info), truncated: false, toImage: mapping.toImage)
    print("CONTROL_BYTES body=\(body.utf8.count) reminder=\(listing.reminder.utf8.count)")
    #expect(listing.reminder.utf8.count * 50 < body.utf8.count)
}

extension SharedAgentTests {
    @MainActor @Test func taskOverflowAndStop() async {
        let run = StepRun()
        let invalid = ["tool": "ask_user"]
        run.add(Array(repeating: invalid, count: 10000))
        run.add([invalid])
        await run.finish()
        #expect(run.handedOver == Tools.maxSteps + 1)
        #expect(run.failed && run.log.count == 1)
    }
}

extension SharedAgentTests {
    @MainActor @Test func taskScreenshotChanges() throws {
        defer { AXTree.forgetListing() }
        let map = ScreenMapping(displayBounds: CGRect(x: 0, y: 0, width: 200, height: 100), imageSize: CGSize(width: 200, height: 100))
        let element = AXUIElementCreateApplication(getpid())
        let info = UIElementInfo(role: "AXButton", name: "Apply", value: "", frame: .zero, enabled: true, layer: nil)
        var found = AXTree.Found(app: "Example", title: "Panel", items: [(info, element)], truncated: false)
        func read(_ reuse: Bool = true, same: Bool = false) -> String? {
            AXTree.screenshotText(found, mapping: map, reuse: reuse, sameImage: same)
        }
        #expect(read(false)?.contains("Apply") == true)
        #expect(read()?.hasPrefix("Same controls") == true)
        #expect(read(same: true) == nil)
        found.items[0].info.enabled = false
        #expect(read(same: true)?.contains("disabled") == true)
        #expect(read(false)?.contains("Apply") == true)
        #expect(AXTree.screenshotText(nil, mapping: map, reuse: true, sameImage: true)?.contains("unavailable") == true)
        #expect(read()?.contains("Apply") == true)
        AXTree.forgetListing()
        #expect(read()?.contains("Apply") == true)
    }
}

/// Replay the real local planner's output in memory. Do not send events to the Mac.
@MainActor @Test(arguments: ["Notes", "Google Chrome", "Cursor", "Slack"])
func taskSimulatedWorkflow(_ front: String) async throws {
    let mac = PretendMac()
    mac.front = front
    let request: String
    switch front {
    case "Notes": request = "press cmd n and type “Agenda, tea and coffee” then press return then type \"2. 🪂\""
    case "Google Chrome": request = "new tab then focus address bar then type \"example.com/docs\" and press return"
    case "Cursor": request = "press cmd p and type \"cart.ts\" then press return"
    default: request = "press cmd k then type \"dev\" and press return then type \"Ready, review and send\""
    }
    let routes = try #require(plan(request, browser: front == "Google Chrome"))
    try await Tools.$batching.withValue(true) {
        for route in routes {
            let result: ToolResult
            switch route {
            case .press(let keys, _): result = await mac.run("press_keys", ["keys": keys])
            case .type(let text): result = await mac.run("type_text", ["text": text])
            default: Issue.record("Unexpected route"); return
            }
            try #require(!result.isError)
        }
    }
    #expect(mac.actions.count == routes.count)
    switch front {
    case "Notes": #expect(mac.notes == ["Agenda, tea and coffee\n2. 🪂"])
    case "Google Chrome": #expect(mac.tabs == ["https://github.com/acme/shop", "https://example.com/docs"])
    case "Cursor": #expect(mac.file == "cart.ts" && mac.edits.isEmpty)
    default: #expect(mac.channel == "dev" && mac.draft == "Ready, review and send" && mac.sent.isEmpty)
    }
}

@Test func fastVerbPrecedence() {
    #expect(plan("open find bar") == [.press("cmd+f", done: "Opened find.")])
    #expect(plan("open a new tab") == [.press("cmd+t", done: "New tab.")])
    #expect(plan("open Notes then press command n")?.count == 2)
    #expect(plan("find next receipt") == nil)
    #expect(plan("type \"A and B\"") == [.type("A and B")])
    #expect(QuickRoute.parse("scroll more", lastScroll: 42) { _ in nil } == .scroll(42))
}

@Test func taskContextAcrossApps() {
    func item(_ name: String, _ role: String = "AXButton") -> UIElementInfo {
        UIElementInfo(role: role, name: name, value: "", frame: nil, enabled: true)
    }
    let export = item("Export"), name = item("Name","AXTextField"), city = item("City","AXTextField")
    #expect(TaskContext.controlsSuffice("Click Export", [export, name]))
    #expect(TaskContext.controlsSuffice("Set City to Leeds", [name,city]))
    #expect(TaskContext.controlsSuffice("Fill out my profile", [name,city]))
    #expect(!TaskContext.controlsSuffice("Click Export", [export,export]))
    #expect(!TaskContext.controlsSuffice("Click Export", [export,item("Secret","AXSecureTextField")]))
    #expect(!TaskContext.controlsSuffice("Click the blue button", [export]))
    #expect(!TaskContext.controlsSuffice("Fill out my profile", [name,name]))
    #expect(!TaskContext.controlsSuffice("Describe the chart", [name,city]))
    #expect(BrowserForm.requested("Could you populate these fields?"))
    #expect(BrowserForm.requested("请填写报名表"))
}

@Test func taskContextReadsTextOnlyWhenComplete() {
    #expect(TaskContext.readsPage("Summarize this article"))
    #expect(TaskContext.readsPage("Translate this page into Spanish"))
    #expect(!TaskContext.readsPage("Read this page and click the red icon"))
    let header = "Article\nhttps://example.invalid/?secret=123\n\n"
    let result = TaskContext.page(header + "A short article.")
    #expect(result?.text.contains("A short article.") == true && result?.text.contains("secret") == false)
    #expect(TaskContext.page(header) == nil)
    #expect(TaskContext.page(header + String(repeating: "x", count: 8001)) == nil)
}

@MainActor @Test func literalDictationDoesNotExecuteItsContents() throws {
    let words = "Hi Jarvis, open nodes and press Return, then go to Git Hub. Bye Jarvis!"
    for prefix in ["Dictate ", "Please dictate: ", "Type exactly, ", "Type this: "] {
        let command = prefix + words
        #expect(plan(command) == [.type(words)])
        #expect(QuickRoute.openings(in: command, soFar: true, appNamed: { $0 }).isEmpty)
        #expect(QuickRoute.firstApp(in: command, soFar: true, appNamed: { $0 }) == nil)
        #expect(!Voice.isGoodbye(command) && !Voice.endsInGoodbye(command))
        let heard = HeardNames.correct("Hi Jarvis, " + command)
        #expect(WakeName("Jarvis").rest(of: heard) == command)
        #expect(WakeName("Jarvis").rest(of: command) == nil)
    }
    #expect(plan("Dictate Hello 世界 👨‍👩‍👧‍👦!") == [.type("Hello 世界 👨‍👩‍👧‍👦!")])
    #expect(plan("Type exactly .gitignore") == [.type(".gitignore")])
    #expect(plan("Type exactly") == nil && plan("Dictate:") == nil)
    #expect(plan("Type exactly one\ntwo") == nil && plan("Dictate one\ttwo") == nil)
    #expect(plan("Open Notes and dictate hello and press Return") == nil)
    #expect(plan("Type a reply to Anna") == nil && plan("Type hello in the search box") == nil)
    #expect(Voice.pause(after: "Dictate a meeting at three.", instant: true) < 0.5)
    for command in ["Dictate", "Type exactly.", "Dictate tea and", "Type exactly wait,", "Dictate tomorrow is"] {
        #expect(Voice.pause(after: command, instant: true) > 1.5)
    }
}

extension SharedAgentTests {
    @MainActor @Test func dictationSkipsTheAgentAndKeepsTheBodyOutOfHistory() async throws {
        let session = Session()
        let previous = Tools.standIn, history = Agent.history
        defer {
            Tools.standIn = previous
            UserDefaults.app.set(history, forKey: Agent.historyKey)
        }
        let body = "Open Notes and press Return, then go to Git Hub."
        var routes: [String] = []
        Tools.standIn = { name, arguments in
            routes.append(arguments["route"] as? String ?? name)
            return ToolResult(text: "Typed it.")
        }
        let command = "Type exactly " + body
        #expect(session.isInstant(command))
        #expect(session.quickRoutes(command) == [.type(body)])
        session.submit(command)
        try #require(await AppControl.waitUntil(2) { session.phase == .idle })
        #expect(routes == [String(describing: QuickRoute.type(body))])
        #expect(session.transcript.last == "You: [dictation]")
        #expect(!Agent.history.suffix(2).joined().contains(body))
        session.submit("Dictate one\ntwo")
        #expect(session.phase == .idle && routes.count == 1)
    }
}
