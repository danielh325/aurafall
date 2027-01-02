import AppKit
import SwiftUI
import Testing
@testable import Aurafall

@Test func parsesCompleteHTTPRequestOnly() {
    let body = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
    let raw = "POST /mcp HTTP/1.1\r\nAuthorization: Bearer abc\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    let full = HTTPRequest.parse(Data(raw.utf8))
    #expect(full?.method == "POST")
    #expect(full?.headers["authorization"] == "Bearer abc")
    #expect(full?.body == Data(body.utf8))
    #expect(HTTPRequest.parse(Data(raw.dropLast(5).utf8)) == nil)   // body still arriving
}

@Test func mapsImagePixelsToScreenPoints() {
    let m = ScreenMapping(displayBounds: CGRect(x: 1440, y: 0, width: 2880, height: 1800), imageSize: CGSize(width: 1440, height: 900))
    #expect(m.toScreen(x: 720, y: 450) == CGPoint(x: 2880, y: 900))
    #expect(m.toImage(CGPoint(x: 2880, y: 900)) == CGPoint(x: 720, y: 450))
}

@Test func parsesColors() {
    #expect(Color(hex: "#FF0000") != nil)
    #expect(Color(hex: "yellow") != nil)
    #expect(Color(hex: "nope") == nil)
}

@Test func resolvesKeys() {
    #expect(KeyCodes.code(for: "return") == 36)
    #expect(KeyCodes.code(for: "t") == 17)
    #expect(KeyCodes.modifier("cmd") == .maskCommand)
    #expect(KeyCodes.code(for: "nokey") == nil)
    #expect(KeyCodes.code(for: "page_down") == KeyCodes.code(for: "pagedown") && KeyCodes.code(for: "_") == nil)
}

@MainActor @Test func mcpHandshakeAndToolList() async throws {
    let initResult = try await MCPServer.result(for: "initialize", params: ["protocolVersion": "2025-06-18"]).get()
    #expect(initResult["protocolVersion"] as? String == "2025-06-18")
    let list = try await MCPServer.result(for: "tools/list", params: [:]).get()
    let names = (list["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
    #expect(names.contains("confirm_action"))
    #expect(names.contains("annotate"))
    #expect(JSONSerialization.isValidJSONObject(list))
}

/// Real round-trip through the user's claude CLI. Opt-in: AURAFALL_E2E=1 swift test --filter e2e
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eClaudeCallsOurMCPTool() async throws {
    Agent.sharesScreen = false
    try MCPServer.shared.start()
    Session.shared.phase = .thinking
    Agent.shared.send("Call the set_status tool with label 'E2E ok', then reply with the single word done.")
    for _ in 0..<240 where Session.shared.phase != .idle { try await Task.sleep(for: .milliseconds(500)) }
    #expect(Session.shared.transcript.contains { $0.contains("set_status") })
    #expect(Session.shared.reply?.lowercased().contains("done") == true)
    Agent.shared.interrupt()
}

@MainActor @Test func barAnchorsToTopSpots() {
    let vf = CGRect(x: 0, y: 0, width: 1440, height: 900)
    #expect(BarController.anchorX("left", in: vf) == 8)
    #expect(BarController.anchorX("center", in: vf) == 720 - BarController.size.width / 2)
    #expect(BarController.anchorX("right", in: vf) == 1440 - BarController.size.width - 8)
}

// MARK: Power-user tools

@Test func appleScriptQuotingEscapesSpecials() {
    #expect(BrowserScript.quote("plain") == "\"plain\"")
    #expect(BrowserScript.quote(#"say "hi" \ bye"#) == #""say \"hi\" \\ bye""#)
    #expect(BrowserScript.quote("a\nb\tc") == #""a\nb\tc""#)
    // A hostile URL can't break out of the string literal.
    let src = BrowserScript.navigate(.safari, url: #"https://x.com/" & do shell script "rm""#, newTab: false)
    #expect(src.contains(#"{URL:"https://x.com/\" & do shell script \"rm\""}"#))
}

@Test func browserScriptsUseRightDictionary() {
    #expect(BrowserScript.runJS(.safari, "1+1").contains("do JavaScript \"1+1\" in current tab of front window"))
    #expect(BrowserScript.runJS(.chrome, "1+1").contains("execute active tab of front window javascript \"1+1\""))
    #expect(BrowserScript.listTabs(.arc).contains("tell application id \"company.thebrowser.Browser\""))
    #expect(BrowserScript.switchTab(.brave, window: 2, tab: 3).contains("set active tab index of window 2 to 3"))
    #expect(BrowserScript.readPage(.safari).contains("text of t"))
    #expect(BrowserScript.readPage(.edge).contains("innerText"))
}

@MainActor @Test func closesOnlyTheTabsItOpened() {
    // Chrome knows a tab by its id, wherever it has gone. Safari only by its place, so the site has to fit too.
    let chrome = BrowserScript.closeOwn(.init(browser: .chrome, host: "example.com", id: "7 1234"))
    #expect(chrome?.contains("is \"1234\" then") == true)
    let safari = BrowserScript.closeOwn(.init(browser: .safari, host: "example.com", id: "7 3"))
    #expect(safari?.contains("tab 3 of window id 7") == true && safari?.contains("u contains \"://example.com\"") == true)
    #expect(BrowserScript.closeOwn(.init(browser: .safari, host: "", id: "7 3")) == nil)
    #expect(BrowserScript.closeOwn(.init(browser: .chrome, host: "example.com", id: "")) == nil)
    // A question at the end: the pages may still be needed.
    #expect(OwnTabs.isDone("Done.") && OwnTabs.isDone(nil) && OwnTabs.isDone(""))
    #expect(!OwnTabs.isDone("Which one do you want? ") && !OwnTabs.isDone("要哪一个？"))
}

@Test func picksBrowser() {
    #expect(Browser.pick(requested: "chrome", frontmost: nil, running: []) == .chrome)
    #expect(Browser.pick(requested: nil, frontmost: "com.brave.Browser", running: ["com.apple.Safari"]) == .brave)
    #expect(Browser.pick(requested: nil, frontmost: "com.apple.finder", running: ["com.microsoft.edgemac"]) == .edge)
    #expect(Browser.pick(requested: nil, frontmost: nil, running: []) == nil)
    #expect(Browser.pick(requested: "netscape", frontmost: nil, running: []) == nil)
}

@Test func explainsScriptFailures() {
    #expect(BrowserScript.explain("Not authorized to send Apple events to Safari.", number: -1743, browser: .safari).contains("Automation"))
    let js = BrowserScript.explain("Executing JavaScript through AppleScript is turned off.", number: 12, browser: .chrome)
    #expect(js.contains("fall back to keyboard/mouse"))
    #expect(BrowserControl.truncate(String(repeating: "a", count: 9000)).hasSuffix("[truncated 1000 chars]"))
}

private struct FakeNode {
    var role: String
    var title = ""
    var frame = CGRect(x: 0, y: 0, width: 10, height: 10)
    var enabled = true
    var subrole: String?
    var kids: [FakeNode] = []
}

private func fakeInfo(_ n: FakeNode, _ layer: String?) -> UIElementInfo {
    UIElementInfo(role: n.role, name: UIElementInfo.clean([n.title]), value: "", frame: n.frame, enabled: n.enabled, layer: layer)
}

@Test func collectsAndOrdersUIElements() {
    let tree = FakeNode(role: "AXWindow", title: "Doc", kids: [
        FakeNode(role: "AXGroup", kids: [
            FakeNode(role: "AXStaticText", title: "Hello", frame: CGRect(x: 0, y: 0, width: 50, height: 10)),
            FakeNode(role: "AXButton", title: "Later", frame: CGRect(x: 0, y: 200, width: 10, height: 10)),
            FakeNode(role: "AXButton", title: "Earlier", frame: CGRect(x: 0, y: 100, width: 10, height: 10)),
            FakeNode(role: "AXButton", title: "Off", enabled: false),
            FakeNode(role: "AXButton", title: "Invisible", frame: .zero),
        ]),
        FakeNode(role: "AXScrollBar", kids: [FakeNode(role: "AXButton", title: "pruned")]),
        FakeNode(role: "AXWindow", subrole: "AXDialog", kids: [FakeNode(role: "AXButton", title: "OK", frame: CGRect(x: 0, y: 300, width: 10, height: 10))]),
    ])
    let all = UIElementCollector.collect(roots: [tree], children: { $0.kids }, info: fakeInfo, subrole: { $0.subrole })
    #expect(Set(all.map(\.info.name)) == ["Hello", "Later", "Earlier", "Off", "OK"])   // window, group, zero-size, scrollbar skipped
    let (kept, truncated) = UIElementOrdering.ordered(all)
    #expect(!truncated)
    #expect(kept.map(\.info.name) == ["OK", "Earlier", "Later", "Off", "Hello"])       // dialog, enabled (reading order), disabled, text
    let text = UIElementOrdering.render(kept.map(\.info), truncated: false) { CGPoint(x: $0.x * 2, y: $0.y * 2) }
    #expect(text.hasPrefix("#1 button \"OK\" (in open dialog) @10,610\n#2 button \"Earlier\" @10,210"))
    #expect(text.contains("#4 button \"Off\" (disabled) @10,10"))

    let capped = UIElementOrdering.ordered(all, limit: 2)
    #expect(capped.truncated && capped.items.map(\.info.name) == ["OK", "Earlier"])
    let wide = FakeNode(role: "AXList", kids: (0..<50).map { FakeNode(role: "AXCell", title: "c\($0)") })
    #expect(UIElementCollector.collect(roots: [wide], children: { $0.kids }, info: fakeInfo, subrole: { _ in nil }, maxVisited: 11).count == 10)
    #expect(UIElementCollector.collect(roots: [tree], children: { $0.kids }, info: fakeInfo, subrole: { $0.subrole }, maxDepth: 1).isEmpty)
}

@Test func detectsStaleElements() {
    let then = UIElementInfo(role: "AXButton", name: "Save", value: "", frame: CGRect(x: 10, y: 10, width: 40, height: 20), enabled: true)
    var now = then
    now.frame = CGRect(x: 10.6, y: 9.5, width: 40, height: 20)
    now.value = "typed"
    #expect(UIElementCheck.changed(then, now) == nil)
    #expect(UIElementCheck.changed(then, nil) == "element gone")
    now.name = "Save As"
    #expect(UIElementCheck.changed(then, now) == "label changed")
    now.name = "Save"; now.frame = CGRect(x: 30, y: 10, width: 40, height: 20)
    #expect(UIElementCheck.changed(then, now) == "moved or resized")
}

/// A page scrolls to whatever is used on it, and then the rest of the list has moved by the same distance.
@Test func whatScrolledAlongIsStillTheSame() {
    let then = UIElementInfo(role: "AXRadioButton", name: "Yes", value: "0", frame: CGRect(x: 10, y: 900, width: 40, height: 20), enabled: true)
    func changed(_ y: CGFloat, _ width: CGFloat = 40, by scrolled: CGFloat) -> String? {
        var now = then
        now.frame = CGRect(x: 10, y: y, width: width, height: 20)
        return UIElementCheck.changed(then, now, scrolled: CGVector(dx: 0, dy: scrolled))
    }
    #expect(changed(600.6, by: -300) == nil && changed(900, by: -300) == nil)   // the second is outside of what scrolls
    #expect(changed(690, by: -300) == "moved or resized")   // the "Yes" of the next question
    #expect(changed(600, 60, by: -300) == "moved or resized" && changed(600, by: 0) == "moved or resized")
}

@Test func elementTextDedupesAndTrims() {
    let s = UIElementInfo.clean(["OK", "OK", nil, String(repeating: "v", count: 200)])
    #expect(s.hasPrefix("OK — vvv"))
    #expect(s.count == UIElementInfo.textLimit + 1)
}

@Test func classifiesAppTargets() {
    #expect(AppTarget.classify("Safari") == .name("Safari"))
    #expect(AppTarget.classify("com.apple.Notes") == .bundleID("com.apple.Notes"))
    #expect(AppTarget.classify("Visual Studio Code.app") == .name("Visual Studio Code.app"))
    #expect(AppTarget.classify("/tmp/a.pdf") == .path("/tmp/a.pdf"))
    #expect(AppTarget.classify("https://www.example.com/a") == .page(URL(string: "https://www.example.com/a")!))
    #expect(AppTarget.classify("~/x.txt") == .path(NSHomeDirectory() + "/x.txt"))
}

@Test func tilesWindows() {
    let vf = CGRect(x: 0, y: 25, width: 1440, height: 875)
    #expect(WindowLayout.frame("tile_left", in: vf) == CGRect(x: 0, y: 25, width: 720, height: 875))
    #expect(WindowLayout.frame("tile_right", in: vf) == CGRect(x: 720, y: 25, width: 720, height: 875))
    #expect(WindowLayout.frame("nope", in: vf) == nil)
    let left = CGRect(x: 0, y: 25, width: 720, height: 875)
    #expect(WindowLayout.isAt(left, CGRect(x: 0, y: 25, width: 800, height: 870)))        // an app that can't get narrower
    #expect(!WindowLayout.isAt(left, CGRect(x: 0, y: 25, width: 1440, height: 875)) && !WindowLayout.isAt(left, CGRect(x: 90, y: 25, width: 720, height: 875)))
    #expect(WindowLayout.topLeft(CGRect(x: 0, y: 0, width: 1440, height: 875), primaryHeight: 900) == CGRect(x: 0, y: 25, width: 1440, height: 875))
}

@MainActor @Test func parsesMenuPaths() throws {
    #expect(try PowerTools.menuPath(["File", " New Window "]) == ["File", "New Window"])
    #expect(try PowerTools.menuPath("View > Enter Full Screen") == ["View", "Enter Full Screen"])
    #expect(throws: ToolError.self) { try PowerTools.menuPath([]) }
}

@MainActor @Test func toolListIncludesPowerTools() async throws {
    let list = try await MCPServer.result(for: "tools/list", params: [:]).get()
    let tools = try #require(list["tools"] as? [[String: Any]]), names = Set(tools.compactMap { $0["name"] as? String })
    let steps = try #require(tools.first { $0["name"] as? String == "do_steps" }?["description"] as? String)
    func isAction(_ name: String) -> Bool { steps.contains("\n\(name)(") }
    let expected = ["list_apps", "quit_app", "hide_app", "activate_app", "open_app", "list_windows", "window_action",
                    "click_dock_item", "show_desktop", "mission_control", "switch_space", "spotlight", "menu_select",
                    "ui_tree", "ui_press", "press_when_shown", "ui_set_value", "browser_tabs", "browser_navigate", "browser_switch_tab",
                    "browser_close_tab", "browser_back", "browser_forward", "browser_reload", "browser_read", "browser_run_js"]
    #expect(expected.allSatisfy(isAction) && PowerTools.mutating.allSatisfy(isAction))
    // Each tool is listed once: as a line for do_steps, or by itself if it can't run in a batch.
    for name in Tools.definitions.compactMap({ $0["name"] as? String }) { #expect(isAction(name) != names.contains(name), "\(name)") }
    #expect(steps.contains("\nclick(x, y, button?, clicks?) Move the cursor to a point and click. button: left (default) or right; clicks: 1 (default)"))
    #expect(StepRun.notInBatches.subtracting([ReactionLog.toolName]).isSubset(of: names))
    #expect(JSONSerialization.isValidJSONObject(list))
}

/// Compiles every generated browser script against installed browsers' dictionaries (no execution).
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eBrowserScriptsCompile() {
    for b in Browser.allCases where NSWorkspace.shared.urlForApplication(withBundleIdentifier: b.rawValue) != nil {
        let sources = [BrowserScript.listTabs(b), BrowserScript.navigate(b, url: "https://example.com", newTab: true),
                       BrowserScript.navigate(b, url: "https://example.com", newTab: false), BrowserScript.switchTab(b, window: 1, tab: 1),
                       BrowserScript.openOwn(b, url: "https://example.com"), BrowserScript.closeOwn(.init(browser: b, host: "example.com", id: "12 3"))!,
                       BrowserScript.closeTab(b, window: 1, tab: 2), BrowserScript.runJS(b, "1+1"), BrowserScript.runJS(b, BrowserForm.capture("Fill this form")), BrowserScript.readPage(b)]
            + (b.isSafari ? [] : [BrowserScript.isLoading(b)])
        for src in sources {
            var err: NSDictionary?
            let ok = NSAppleScript(source: src)?.compileAndReturnError(&err) ?? false
            #expect(ok, "\(b.name) failed to compile: \(err ?? [:])\n\(src)")
        }
    }
}

@Test func plainTextStripsMarkdown() {
    #expect("## **Done** — opened `Safari`".plainText == "Done — opened Safari")
    #expect("- one\n* two\n1. three".plainText == "one\ntwo\nthree")
    #expect("[Apple](https://apple.com) ☐ task".plainText == "Apple ☐ task")
}

@MainActor @Test func historyIsCappedAndTrimmed() {
    Agent.clearHistory()
    for i in 0..<(Agent.historyLimit + 5) { Agent.record("User: \(i) " + String(repeating: "x", count: 600)) }
    #expect(Agent.history.count == Agent.historyLimit)
    #expect(Agent.history.allSatisfy { $0.count <= 400 })
    #expect(Agent.history.first?.hasPrefix("User: 5 ") == true)
    Agent.clearHistory()
}

@MainActor @Test func userMessageCarriesTheScreen() throws {
    func content(_ screen: ToolResult?) throws -> [[String: Any]] {
        let line = try Agent.userMessage("hi", screen: screen)
        #expect(line.last == 0x0A && !line.dropLast().contains(0x0A))
        let obj = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
        return try #require((obj["message"] as? [String: Any])?["content"] as? [[String: Any]])
    }
    #expect(try content(nil).map { $0["type"] as? String } == ["text"])
    #expect(try content(ToolResult(text: "Screen unchanged")).map { $0["type"] as? String } == ["text", "text"])
    let full = try content(ToolResult(text: "Screen", imageBase64: "QUJD"))
    #expect((full.last?["source"] as? [String: Any])?["data"] as? String == "QUJD")
}

@MainActor @Test func waitUntilStopsEarlyOrTimesOut() async {
    var polls = 0
    let start = Date()
    #expect(await AppControl.waitUntil(60) { polls += 1; return polls == 3 })
    #expect(Date().timeIntervalSince(start) < 30)   // far from the limit, even on a busy Mac
    #expect(await AppControl.waitUntil(0.05) { false } == false)
}

@Test func permissionGuideSitsUnderSettings() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 944), size = PermissionGuide.size
    let roomy = PermissionGuide.origin(below: CGRect(x: 400, y: 300, width: 700, height: 600), in: screen)
    #expect(roomy == CGPoint(x: 750 - size.width / 2, y: 300 - size.height - 8))
    let low = PermissionGuide.origin(below: CGRect(x: 1300, y: 10, width: 700, height: 900), in: screen)
    #expect(low == CGPoint(x: screen.maxX - size.width, y: 8))   // stays on screen
}

@Test func perAppPermissionStatesAreExclusive() {
    #expect(!(Permissions.accessibility && Permissions.someAppsOnly))
    #expect(!Permissions.someAppsOnly || Permissions.perAppControl)
}

@Test func elementNumbersAreNeverReused() {
    func item(_ name: String) -> (info: UIElementInfo, element: String) {
        (UIElementInfo(role: "AXButton", name: name, value: "", frame: nil, enabled: true, layer: nil), name)
    }
    var book = ElementBook<String>()
    #expect(book.add([item("Save"), item("Cancel")]) == 1)
    #expect(book.add([item("Delete")]) == 3)
    #expect(book[2]?.element == "Cancel" && book[3]?.element == "Delete")   // a press planned from the first list still means Cancel
    #expect(book[0] == nil && book[4] == nil)
    _ = book.add((0..<ElementBook<String>.keep).map { item("\($0)") })
    #expect(book[3] == nil && book[4]?.element == "0")
    #expect(UIElementOrdering.render([item("Ok").info], from: 7, truncated: false) { $0 } == "#7 button \"Ok\"")
}

@Test func elementReadingStopsAtItsDeadline() {
    let found = UIElementCollector.collect(roots: [0], children: { [$0 + 1] }, info: { _, _ in
        UIElementInfo(role: "AXButton", name: "x", value: "", frame: CGRect(x: 0, y: 0, width: 9, height: 9), enabled: true, layer: nil)
    }, subrole: { _ in nil }, until: .distantPast)
    #expect(found.isEmpty)
}

@Test func passwordAppsAreRecognised() {
    #expect(PasswordApps.matches("com.1password.1password") && PasswordApps.matches("com.apple.Passwords"))
    #expect(!PasswordApps.matches("com.apple.Safari") && !PasswordApps.matches(nil))
}

/// A head start stays invisible and harmless until confirmed. Opt-in: AURAFALL_E2E=1 swift test --filter e2eEarlyStart
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eEarlyStartWaitsForTheUser() async throws {
    AppSettings.shared.speakReplies = false
    defer { AppSettings.shared.speakReplies = true }
    Agent.sharesScreen = false
    try MCPServer.shared.start()
    let session = Session.shared, agent = Agent.shared
    var labels: [String] = []
    // Every change, as the reply can come right after the step, sooner than anybody looks again.
    let changes = session.$phase.sink { if case .acting(let label) = $0, label != "Working", labels.last != label { labels.append(label) } }
    defer { changes.cancel() }
    func watch(_ seconds: Double, until done: () -> Bool) async throws -> Double {
        let start = Date()
        while !done(), Date().timeIntervalSince(start) < seconds { try await Task.sleep(for: .milliseconds(10)) }
        return Date().timeIntervalSince(start)
    }
    func ask(_ label: String) -> String { "Call set_status with the label '\(label)', then reply with only the word \(label)." }
    let clock = Date()
    func at() -> String { String(format: "%.2f", Date().timeIntervalSince(clock)) }
    session.phase = .idle; session.reply = nil
    agent.prewarm()
    try await Task.sleep(for: .seconds(8))

    // Held back while the user might still be talking.
    agent.startEarly(ask("Apple"))
    _ = try await watch(4) { false }
    #expect(session.startedEarly && session.reply == nil && labels.isEmpty)
    session.phase = .thinking
    agent.send(ask("Apple"))
    print("EARLY confirmed: action after \(try await watch(20) { labels.contains("Apple") }) s, finished after \(try await watch(20) { session.phase == .idle }) s, reply \(session.reply ?? "nil")")
    #expect(labels == ["Apple"] && session.reply?.contains("Apple") == true)

    // The user went on talking: only the full request counts, whether the cut-off one had just been sent or was ready to act.
    for (wait, first, second) in [(0.4, "Banana", "Cherry"), (2.5, "Mango", "Peach")] {
        labels = []; session.reply = nil; session.phase = .idle
        agent.startEarly(ask(first))
        _ = try await watch(wait) { false }
        session.phase = .thinking
        agent.send(ask(second))
        let action = try await watch(20) { labels.contains(second) }
        _ = try await watch(20) { session.phase == .idle }
        print("EARLY replaced after \(wait) s: action after \(action) s, labels \(labels), reply \(session.reply ?? "nil") at \(at())")
        #expect(labels == [second])
        #expect(session.reply?.contains(second) == true && session.reply?.contains(first) == false)
    }

    // Without a head start, for comparison.
    labels = []; session.reply = nil; session.phase = .thinking
    agent.send(ask("Plum"))
    print("EARLY none: action after \(try await watch(20) { labels.contains("Plum") }) s")
    _ = try await watch(20) { session.phase == .idle }
    agent.interrupt()
}

/// These share the one agent and its tools, so they run one at a time.
@Suite(.serialized) struct SharedAgentTests {
    /// Whoever runs the tests is using this screen.
    @MainActor @Test func testsNeverShowTheBar() {
        _ = NSApplication.shared   // as any window made by a test does
        #expect(NSApp != nil && !BarController.isInApp)
        BarController.shared.reveal()
        #expect(!BarController.shared.isVisible)
    }

    @MainActor @Test func whatOpenedWhileTheUserWasTalkingIsNotOpenedAgain() async throws {
        let mac = PretendMac(), session = Session.shared, agent = Agent.shared, speaks = AppSettings.shared.speakReplies
        let safari = QuickRoute.openApp("Safari"), site = QuickRoute.openURL(URL(string: "https://github.com")!)
        AppSettings.shared.speakReplies = false
        Tools.standIn = { await mac.run($0, $1) }
        defer { (Tools.standIn, agent.opened, session.phase, AppSettings.shared.speakReplies) = (nil, [], .idle, speaks) }
        session.phase = .idle
        func done(_ text: String, opened: [QuickRoute]) async -> [String] {
            let before = mac.log.count
            agent.startOpening(opened)
            agent.opened = opened
            session.submit(text)
            agent.opened = []
            #expect(await AppControl.waitUntil(5) { !session.isWorking })
            return mac.log.dropFirst(before).map { "\($0.name) \($0.detail)" }
        }
        let both = await done("Open Safari, go to GitHub and scroll down", opened: [safari, site])
        #expect(both.count == 3 && both[0].hasPrefix("open_app") && both[1].hasPrefix("open_url") && both[2].contains("scroll"), "\(both)")
        #expect(session.reply == "Opened Safari. Opened github.com. ok")
        let app = await done("Open Safari and scroll down", opened: [safari])   // they may have clicked elsewhere since
        #expect(app.count == 3 && app[1].contains("openApp") && app[2].contains("scroll"), "\(app)")
    }

    /// A field of several lines could also take Return for a new line.
    @MainActor @Test func returnSendsWhatWasTypedInTheBar() throws {
        let session = Session.shared, draft = session.input
        defer { session.input = draft }
        session.input = ""
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: BarController.size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: BarView().environmentObject(session).environmentObject(AppSettings.shared))
        window.layoutIfNeeded()
        func field(in view: NSView) -> NSView? { view is NSTextField ? view : view.subviews.lazy.compactMap(field).first }
        #expect(window.makeFirstResponder(try #require(field(in: window.contentView!))))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("stop", replacementRange: editor.selectedRange())
        #expect(session.input == "stop")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(session.input.isEmpty)
    }

    @MainActor @Test func agentStreamUpdatesReplyAndPhase() {
        AppSettings.shared.speakReplies = false   // keep the test run silent
        defer { AppSettings.shared.speakReplies = true }
        let session = Session.shared
        session.phase = .thinking
        Agent.shared.handle(["type": "assistant", "message": ["content": [["type": "text", "text": "Opening Safari"]]]])
        #expect(session.reply == "Opening Safari")
        Agent.shared.handle(["type": "assistant", "message": ["content": [], "usage": ["input_tokens": 3, "cache_read_input_tokens": 9000, "cache_creation_input_tokens": 200]]])
        #expect(Agent.shared.contextTokens == 9203)
        Agent.shared.handle(["type": "result", "total_cost_usd": 0.01, "usage": ["input_tokens": 10, "output_tokens": 5]])
        #expect(session.phase == .idle)
        let before = AppSettings.shared.usageWeekCost
        Agent.shared.handle(["type": "result", "total_cost_usd": 0.03])   // a running total: 0.02 more than last time
        #expect(abs(AppSettings.shared.usageWeekCost - before - 0.02) < 0.0001)
    }

    @Test func onlyDotsAreNoWords() {
        for text in ["", "…", "...", ". . .", "。。。", "……", " …\n", "*…*", "?"] { #expect(text.isWordless, "\(text)") }
        for text in ["ok", "好", "4", "…and done.", "👍", "$5", "50%"] { #expect(!text.isWordless, "\(text)") }
    }

    /// Told not to respond, Claude answers "…": nothing may appear, be read aloud or be kept.
    @MainActor @Test func aReplyOfDotsIsSilence() {
        let session = Session.shared, agent = Agent.shared, settings = AppSettings.shared
        let (speaks, history) = (settings.speakReplies, Agent.history)
        settings.speakReplies = true
        defer { settings.speakReplies = speaks; Speaker.shared.stop(); session.reply = nil }
        func stream(_ parts: [String]) {
            agent.handle(["type": "stream_event", "event": ["type": "message_start"]])
            for part in parts {
                agent.handle(["type": "stream_event", "event": ["type": "content_block_delta", "delta": ["type": "text_delta", "text": part]]])
                #expect(session.reply == nil)
                #expect(!Speaker.shared.isSpeaking)
            }
        }
        for parts in [["…"], [".", ".", "."], ["…", "\n\n", "…"]] {
            Speaker.shared.stop()
            (session.reply, session.phase) = (nil, .thinking)
            stream(parts)
            agent.handle(["type": "assistant", "message": ["content": [["type": "text", "text": parts.joined()]]]])
            agent.handle(["type": "result"])
            #expect(session.reply == nil && session.visibleReply == nil && session.phase == .idle)
            #expect(!Speaker.shared.isSpeaking)
        }
        #expect(Agent.history == history)
        // What it said while it was still at work isn't read out in its place.
        agent.handle(["type": "assistant", "message": ["content": [["type": "text", "text": "Let me look."]]]])
        agent.handle(["type": "assistant", "message": ["content": [["type": "text", "text": "…"]]]])
        #expect(session.reply == nil)
    }

    @MainActor @Test func rememberAppendsAndCapsMemory() async {
        let settings = AppSettings.shared
        let saved = settings.memory
        defer { settings.memory = saved }
        settings.memory = String(repeating: "x", count: Tools.memoryLimit)
        _ = await Tools.call("remember", ["note": "Uses Google Docs"])
        #expect(settings.memory.hasSuffix("- Uses Google Docs\n"))
        #expect(settings.memory.count == Tools.memoryLimit)
    }

    @MainActor @Test func waitsForWhatAnotherAISays() async {
        let mac = PretendMac()
        Tools.standIn = { await mac.run($0, $1) }
        defer { Tools.standIn = nil; Tools.lastTyped = nil }
        func steps(_ steps: (String, [String: Any])...) async -> ToolResult { await Tools.call("do_steps", ["look": false, "steps": steps.map { ["tool": $0.0, "args": $0.1] }]) }
        let answer = ("wait", ["until": "answer", "seconds": 30] as [String: Any]), enter = ("press_keys", ["keys": "return"] as [String: Any])
        var start = Date()
        let asked = await steps(("open_app", ["name": "ChatGPT"]), ("press_keys", ["keys": "cmd+n"]), ("type_text", ["text": "three names for a habit app"]), enter, answer)
        #expect(asked.text.contains("Streakly") && Date().timeIntervalSince(start) < 8, "\(asked.text)")
        start = Date()
        let session = await steps(("open_app", ["name": "Terminal"]), ("type_text", ["text": "claude \"why is the cart total wrong\""]), enter, answer)
        #expect(session.text.contains("qty") && mac.shell.claude?.asked.count == 1 && Date().timeIntervalSince(start) < 9, "\(session.text)")
        // Words that never come don't hold everything up.
        (start, mac.front, Tools.lastTyped) = (Date(), "Google Chrome", nil)
        let never = await steps(("wait", ["until": "no such words", "seconds": 15]))
        #expect(never.isError && Date().timeIntervalSince(start) < 5, "\(never.text)")
        #expect(WaitRule.isAnswering("Stop streaming") && WaitRule.isAnswering("Attach\nStop \nSend") && WaitRule.isAnswering("✻ Baking… (esc to interrupt)") && !WaitRule.isAnswering("Stop the server, then think again"))
    }

    @Test @MainActor func doStepsRejectsBadBatches() async {
        let empty = await Tools.call("do_steps", ["steps": []])
        #expect(empty.isError)
        let nested = await Tools.call("do_steps", ["steps": [["tool": "ask_user", "args": ["question": "hi"]]]])
        #expect(nested.isError && nested.text.contains("disallowed"))
        let tooMany = await Tools.call("do_steps", ["steps": Array(repeating: ["tool": "clear_annotations"], count: Tools.maxSteps + 1)])
        #expect(tooMany.isError && tooMany.text.contains("Send the rest"))
    }

    @MainActor @Test func stopEndsTheRestOfABatch() async {
        let turn = Agent.shared.turn
        Agent.shared.interrupt()
        let result = await Tools.$turn.withValue(turn) {
            await Tools.call("do_steps", ["look": false, "steps": [["tool": "clear_annotations"], ["tool": "move_mouse", "args": ["x": 1, "y": 1]]]])
        }
        #expect(result.isError && result.text.contains("step 2") && result.text.contains("stopped this request"))
    }

    /// "Stop" ends whatever is under way, however it is put, and never reaches Claude as a request.
    @MainActor @Test func stopWorksInEveryState() async throws {
        let agent = Agent.shared, session = Session.shared, settings = AppSettings.shared, path = settings.claudePath
        let silentClaude = try makeSilentClaude()
        (settings.claudePath, settings.speakReplies) = (silentClaude.path, false)
        agent.interrupt()
        defer {
            agent.interrupt(); Agent.clearHistory()
            (settings.claudePath, settings.speakReplies, session.phase) = (path, true, .idle)
            try? FileManager.default.removeItem(at: silentClaude)
        }
        for said in ["stop", "Okay, stop it.", "No, that's the wrong file. Stop."] {
            session.phase = .thinking
            let turn = agent.turn
            #expect(session.isInstant(said))
            session.submit(said)
            #expect(session.phase == .idle && agent.turn != turn, "\(said)")
            #expect(Tools.$turn.withValue(turn) { Tools.isStopped })
        }
        // While it asks something, "stop" isn't the answer.
        let asked = Task { await session.ask("Which file?") }
        #expect(await AppControl.waitUntil(3) { session.phase == .asking("Which file?") })
        session.submit("Stop.")
        #expect(await asked.value.contains("stopped the session") && session.phase == .idle)
        // With nothing to stop, nothing happens; other uses of the word are requests.
        let turn = agent.turn
        session.submit("stop")
        #expect(session.phase == .idle && agent.turn == turn)
        #expect(!session.isInstant("Write hi. Stop."))
        session.phase = .thinking
        #expect(!session.isInstant("Then stop the server"))
    }

    /// Someone quicker than the warm-up doesn't cancel it before Claude has begun, which would make Claude forget what was said before.
    @MainActor @Test func aWarmUpIsLeftToBegin() async throws {
        let agent = Agent.shared, session = Session.shared, settings = AppSettings.shared
        let claude = try makeClaude("while read -r line; do printf '%s\\n' \"$line\" >> \"$0.heard\"; echo '{\"type\":\"result\"}'; done")
        agent.interrupt()
        (settings.claudePath, settings.speakReplies, Agent.sharesScreen, session.phase) = (claude.path, false, false, .idle)
        defer {
            agent.interrupt(); Agent.clearHistory()
            (settings.claudePath, settings.speakReplies, Agent.sharesScreen, session.phase) = ("", true, true, .idle)
            for file in [claude.path, claude.path + ".heard"] { try? FileManager.default.removeItem(atPath: file) }
        }
        agent.prewarm()
        session.submit("Write a haiku about rain.")
        #expect(session.isWorking && !agent.warming)
        #expect(await AppControl.waitUntil(6) { session.phase == .idle })
        let heard = try String(contentsOfFile: claude.path + ".heard", encoding: .utf8).split(separator: "\n")
        #expect(heard.count == 2 && heard[0].contains("starting up") && heard[1].contains("haiku"), "\(heard)")
    }

    /// Claude keeps a conversation for an hour, so a word now and then saves starting again; nobody sees it, and it ends once it doesn't help.
    @MainActor @Test func claudeIsKeptReadyWhileNobodyAsks() async throws {
        let agent = Agent.shared, session = Session.shared, settings = AppSettings.shared, usual = Agent.refreshAfter
        let claude = try makeClaude("""
        n=0; while read -r line; do printf '%s\\n' "$line" >> "$0.heard"; n=$((n+1))
        [ $n -lt 4 ] && read=7000 || read=0
        [ $n -eq 2 ] && read=0 && failed=true || failed=false   # once without a connection
        echo "{\\"type\\":\\"result\\",\\"is_error\\":$failed,\\"usage\\":{\\"cache_read_input_tokens\\":$read}}"; done
        """)
        agent.interrupt()
        (settings.claudePath, settings.speakReplies, Agent.sharesScreen, Agent.refreshAfter, session.phase, session.reply) = (claude.path, false, false, 0.3, .idle, nil)
        defer {
            agent.interrupt(); Agent.clearHistory()
            (settings.claudePath, settings.speakReplies, Agent.sharesScreen, Agent.refreshAfter, session.phase, session.reply) = ("", true, true, usual, .idle, nil)
            for file in [claude.path, claude.path + ".heard"] { try? FileManager.default.removeItem(atPath: file) }
        }
        func heard() -> [Substring] { ((try? String(contentsOfFile: claude.path + ".heard", encoding: .utf8)) ?? "").split(separator: "\n") }
        session.submit("Write a haiku about rain.")
        #expect(await AppControl.waitUntil(6) { heard().count == 4 && !agent.warming })
        #expect(heard()[0].contains("haiku") && heard()[1...].allSatisfy { $0.contains("keeps you ready") }, "\(heard())")
        #expect(session.phase == .idle && session.reply == nil && agent.isRunning)
        try await Task.sleep(for: .seconds(1))
        #expect(heard().count == 4)   // the last one had to read everything again
        session.submit("Another one.")
        #expect(await AppControl.waitUntil(6) { heard().count == 5 && session.phase == .idle })
    }

    /// What Aurafall did by itself is told to Claude with the next request, unless the conversation was forgotten in between.
    @MainActor @Test func whatWasDoneIsForgottenWithTheConversation() async throws {
        let agent = Agent.shared, session = Session.shared, settings = AppSettings.shared
        let claude = try makeClaude("exec cat >> \"$0.heard\"")
        agent.interrupt()
        (settings.claudePath, settings.speakReplies, Agent.sharesScreen, session.phase, session.reply) = (claude.path, false, false, .idle, nil)
        defer {
            agent.interrupt(); Agent.clearHistory()
            (settings.claudePath, settings.speakReplies, Agent.sharesScreen, session.phase, session.reply) = ("", true, true, .idle, nil)
            for file in [claude.path, claude.path + ".heard"] { try? FileManager.default.removeItem(atPath: file) }
        }
        func heard(_ text: String) -> Int { ((try? String(contentsOfFile: claude.path + ".heard", encoding: .utf8)) ?? "").components(separatedBy: text).count - 1 }
        for (poem, isForgotten) in [("haiku", false), ("limerick", true)] {
            agent.note("Opened the garden plan.")
            if isForgotten { Agent.clearHistory() }
            session.submit("Write a \(poem) about rain.")
            #expect(await AppControl.waitUntil(6) { heard(poem) == 1 })
            #expect(heard("garden plan") == 1)
            agent.interrupt()
            session.phase = .idle
        }
    }

    /// Without a connection the request isn't lost: it carries on by itself, for a while.
    @MainActor @Test func aRequestCarriesOnAfterTheConnectionBreaks() async throws {
        let agent = Agent.shared, session = Session.shared, settings = AppSettings.shared
        let claude = try makeClaude("exec cat >> \"$0.heard\"")
        agent.interrupt()
        (settings.claudePath, settings.speakReplies, Agent.sharesScreen, session.phase, session.reply) = (claude.path, false, false, .idle, nil)
        defer {
            agent.interrupt(); Agent.clearHistory()
            (settings.claudePath, settings.speakReplies, Agent.sharesScreen, session.phase, session.reply) = ("", true, true, .idle, nil)
            for file in [claude.path, claude.path + ".heard"] { try? FileManager.default.removeItem(atPath: file) }
        }
        func heard(_ text: String) -> Int { ((try? String(contentsOfFile: claude.path + ".heard", encoding: .utf8)) ?? "").components(separatedBy: text).count - 1 }
        func breakOff() {
            agent.handle(["type": "assistant", "error": "server_error", "message": ["content": [["type": "text", "text": "API Error: No response"]]]])
            agent.handle(["type": "result", "is_error": true, "api_error": "no_response", "result": "API Error: No response"])
        }
        session.submit("Write a haiku about rain.")
        #expect(await AppControl.waitUntil(3) { heard("haiku") == 1 })
        agent.handle(["type": "system", "subtype": "api_retry"])
        #expect(session.phase == .acting("Reconnecting"))
        breakOff()
        #expect(session.phase == .acting("Reconnecting") && session.isWorking && session.reply == nil)
        #expect(await AppControl.waitUntil(3) { heard("Carry on") == 1 })
        agent.handle(["type": "stream_event", "event": ["type": "message_start"]])
        #expect(session.phase == .thinking)
        for _ in 1...Agent.offlineLimit { breakOff() }
        #expect(session.isWorking)
        breakOff()
        #expect(!session.isWorking && session.reply?.contains("internet") == true)
        #expect(await AppControl.waitUntil(3) { heard("Carry on") == 1 + Agent.offlineLimit } && heard("haiku") == 1)
    }

    /// Claude's steps run as they arrive, once each, and a reply that breaks off doesn't cause repeats.
    @MainActor @Test func stepsStartBeforeTheListIsComplete() async throws {
        let mac = PretendMac(), agent = Agent.shared
        Tools.standIn = { await mac.run($0, $1) }
        defer { Tools.standIn = nil; agent.interrupt() }
        func stream(_ event: [String: Any]) { agent.handle(["type": "stream_event", "event": event]) }
        func begin(_ id: String, _ json: String) {
            stream(["type": "message_start"])
            stream(["type": "content_block_start", "content_block": ["type": "tool_use", "id": id, "name": "mcp__aurafall__do_steps"]])
            stream(["type": "content_block_delta", "delta": ["type": "input_json_delta", "partial_json": json]])
        }
        let note: [String: Any] = ["tool": "open_app", "args": ["name": "Notes"]], type: [String: Any] = ["tool": "type_text", "args": ["text": "hi"]]
        begin("a", #"{"look":false,"steps":[{"tool":"open_app","args":{"name":"Notes"}},{"tool":"type_"#)
        #expect(await AppControl.waitUntil(3) { mac.front == "Notes" })
        #expect(agent.cutOffSteps(before: "a") == nil)
        let result = await Tools.call("do_steps", ["look": false, "steps": [note, type]])
        #expect(!result.isError && mac.actions.map(\.name) == ["open_app", "type_text"] && mac.notes == ["hi"])

        begin("b", #"{"steps":[{"tool":"type_text","args":{"text":"!"}},"#)
        #expect(await AppControl.waitUntil(3) { mac.notes == ["hi!"] })
        #expect(agent.cutOffSteps(before: "c")?.contains("type_text") == true)   // "b" never arrived; "c" is the new attempt
        #expect(agent.cutOffSteps(before: "d") == nil)
    }

    /// The user can answer while Claude is still writing the steps, but nothing is done before the whole call is there, and only what was asked.
    @MainActor @Test func theQuestionAppearsWhileTheStepsAreWritten() async throws {
        let mac = PretendMac(), agent = Agent.shared, session = Session.shared, settings = AppSettings.shared, speaks = settings.speakReplies
        var asked: [String] = []
        settings.speakReplies = false
        Tools.standIn = { name, args in
            guard name == "confirm_action", let what = args["description"] as? String else { return await mac.run(name, args) }
            asked.append(what)
            return ToolResult(text: await session.confirm(what, seconds: 20, takesYes: true) ? "approved" : "cancelled")
        }
        defer { Tools.standIn = nil; agent.interrupt(); session.resolveConfirm(false); (settings.speakReplies, session.phase, session.reply) = (speaks, .idle, nil) }
        func stream(_ event: [String: Any]) { agent.handle(["type": "stream_event", "event": event]) }
        func write(_ json: String) { stream(["type": "content_block_delta", "delta": ["type": "input_json_delta", "partial_json": json]]) }
        func begin(_ id: String, _ json: String) {
            stream(["type": "message_start"])
            stream(["type": "content_block_start", "content_block": ["type": "tool_use", "id": id, "name": "mcp__aurafall__confirm_action"]])
            write(json)
        }
        func call(_ what: String) -> Task<ToolResult, Never> {
            Task { await Tools.call("confirm_action", ["description": what, "kind": "sending", "say": "Sent.", "look": false, "steps": [["tool": "type_text", "args": ["text": "hi"]]]]) }
        }
        func isAsked() async -> Bool { await AppControl.waitUntil(3) { session.confirmID != nil } }
        let open = #"{"description":"Send \"hi\" to Maya","kind":"sending","steps":[{"tool":"#, what = #"Send "hi" to Maya"#

        begin("a", #"{"description":"Send \"hi\" to"#)
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.isEmpty)   // not half a question
        write(#" Maya","kind":"sending","steps":[{"tool":"#)
        #expect(await isAsked() && session.phase == .confirming(what))
        session.resolveConfirm(true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(mac.actions.isEmpty)
        #expect(agent.cutOffSteps(before: "a") == nil)
        _ = await call(what).value
        #expect(asked == [what] && mac.actions.map(\.name) == ["type_text"])

        begin("b", open)   // a no counts just as early
        #expect(await isAsked())
        session.resolveConfirm(false)
        #expect(await call(what).value.text.hasPrefix("cancelled") && asked.count == 2 && mac.actions.count == 1)

        begin("c", open)   // a yes to one message is none to another
        #expect(await isAsked())
        session.resolveConfirm(true)
        _ = agent.cutOffSteps(before: "d")
        let other = call("Send it to Sam")
        #expect(await isAsked() && session.phase == .confirming("Send it to Sam"))
        session.resolveConfirm(false)
        #expect(await other.value.text.hasPrefix("cancelled") && mac.actions.count == 1)

        begin("e", open)   // the same id with other words is asked again too
        #expect(await isAsked())
        session.resolveConfirm(true)
        let changed = call("Send it to Lee")
        #expect(await isAsked() && session.phase == .confirming("Send it to Lee"))
        session.resolveConfirm(false)
        #expect(await changed.value.text.hasPrefix("cancelled") && mac.actions.count == 1)

        for retry in [false, true] {   // the reply broke off, whatever the bar shows by then, or the user stopped it
            begin("f", open)
            #expect(await isAsked())
            session.phase = .thinking
            if retry { agent.handle(["type": "system", "subtype": "api_retry"]) } else { stream(["type": "message_start"]) }
            #expect(session.confirmID == nil)
        }
        begin("f", open)
        #expect(await isAsked())
        agent.interrupt()
        #expect(session.confirmID == nil)
        let count = asked.count
        begin("g", open)
        agent.interrupt()   // before it could even be asked
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.count == count && session.confirmID == nil && mac.actions.count == 1)

        // Something else said after the answer: a yes is asked for again, a no stays a no.
        let silentClaude = try makeSilentClaude(), path = settings.claudePath
        settings.claudePath = silentClaude.path
        defer { agent.interrupt(); Agent.clearHistory(); settings.claudePath = path; try? FileManager.default.removeItem(at: silentClaude) }
        agent.send("Tell Maya hi")
        for answer in [true, false] {
            begin("h", open)
            #expect(await isAsked())
            session.resolveConfirm(answer)
            agent.send("Wait, make it friendlier")
            let before = asked.count, late = call(what)
            if answer {
                #expect(await isAsked() && asked.count == before + 1)
                session.resolveConfirm(false)
            }
            #expect(await late.value.text.hasPrefix("cancelled") && asked.count == before + (answer ? 1 : 0) && mac.actions.count == 1)
        }
    }

    /// Claude was told the Mac does all of these, so it has to hear which ones didn't happen.
    @MainActor @Test func aFailedOpeningNamesWhatWasLeftOut() async {
        Agent.shared.startOpening([.openApp("No Such App 4711"), .window(.left, app: "Notes"), .window(.right, app: "Safari")])
        do {
            try await Agent.shared.finishOpening()
            Issue.record("It should have failed")
        } catch {
            let told = (error as? ToolError)?.message ?? ""
            #expect(told.contains("No Such App 4711") && told.contains("didn't get to Notes on the left and Safari on the right"), "\(told)")
        }
    }

    /// A command that opens the browser is still finished when the terminal says so, and nothing more is typed into the browser.
    @MainActor @Test func waitsForTheTerminalBehindTheBrowser() async {
        let mac = PretendMac()
        Tools.standIn = { await mac.run($0, $1) }
        defer { Tools.standIn = nil }
        func step(_ tool: String, _ args: [String: Any]) -> [String: Any] { ["tool": tool, "args": args] }
        let view = [step("open_app", ["name": "Terminal"]), step("type_text", ["text": "gh repo view --web"]), step("press_keys", ["keys": "return"]), step("wait", ["until": "prompt", "seconds": 20])]
        let start = Date(), done = await Tools.call("do_steps", ["steps": view])
        #expect(!done.isError && mac.front == "Google Chrome" && Date().timeIntervalSince(start) < 8)
        let more = await Tools.call("do_steps", ["steps": view + [step("type_text", ["text": "npm test"])]])
        #expect(more.isError && more.text.contains("brought another app") && !mac.shell.ran.contains("npm test"))
        let back = await Tools.call("do_steps", ["steps": view + [step("open_app", ["name": "Terminal"]), step("type_text", ["text": "npm test\n"])]])
        #expect(!back.isError && mac.shell.ran.contains("npm test"))
    }

    /// The reply written along with the steps is given at once, Claude's check can still correct it, and the same words later need no Claude.
    @MainActor @Test func replyComesBeforeTheCheck() async throws {
        let agent = Agent.shared, session = Session.shared, settings = AppSettings.shared, path = settings.claudePath
        let silentClaude = try makeSilentClaude()
        var mac = PretendMac()
        Tools.standIn = { await mac.run($0, $1) }
        (settings.claudePath, settings.speakReplies) = (silentClaude.path, false)
        agent.interrupt(); Routine.forgetAll()
        defer {
            agent.interrupt(); Routine.forgetAll(); Agent.clearHistory()
            (Tools.standIn, settings.claudePath, settings.speakReplies, session.phase) = (nil, path, true, .idle)
            try? FileManager.default.removeItem(at: silentClaude)
        }
        func claude(_ block: [String: Any]) { agent.handle(["type": "assistant", "message": ["content": [block]]]) }
        func ask(_ text: String) async -> ToolResult {
            session.phase = .thinking
            agent.send(text)
            claude(["type": "tool_use", "id": "a", "name": "mcp__aurafall__do_steps"])
            return await Tools.call("do_steps", ["steps": [["tool": "press_keys", "args": ["keys": "cmd+n"]], ["tool": "type_text", "args": ["text": "hi"]]], "say": "I wrote it.", "again": true])
        }

        let told = await ask("In Notes, write hi")
        #expect(told.text.contains("has just been told") && session.reply == "I wrote it." && session.phase == .idle && agent.isChecking)
        claude(["type": "text", "text": "Ok."])
        #expect(session.reply == "I wrote it." && Routine.find("In Notes, write hi") == nil)   // not learned before the check is over
        agent.handle(["type": "result"])
        #expect(!agent.isChecking && Routine.find("please in Notes write hi") != nil)

        mac = PretendMac(); session.reply = nil
        session.submit("In Notes, write hi.")
        #expect(await AppControl.waitUntil(5) { !session.isWorking })
        #expect(mac.notes == ["hi"] && session.reply == "I wrote it.")
        session.submit("No, that's wrong")
        #expect(Routine.count == 0)
        agent.interrupt()

        _ = await ask("In Notes, write hi")
        claude(["type": "text", "text": "It didn't work: Notes is full."])
        agent.handle(["type": "result"])
        #expect(session.reply == "It didn't work: Notes is full." && !agent.isChecking && Routine.count == 0)

        _ = await ask("In Notes, write hi")
        claude(["type": "tool_use", "id": "b", "name": "mcp__aurafall__press_keys"])   // putting something right
        #expect(session.isWorking && !agent.isChecking)
        claude(["type": "text", "text": "ok"])   // and it is right now, so the reply stands
        agent.handle(["type": "result"])
        #expect(session.reply == "I wrote it." && session.phase == .idle && !agent.isChecking)

        _ = await ask("In Notes, write hi")
        func steps(_ tool: String) -> [String: Any] { ["type": "tool_use", "id": "b", "name": "mcp__aurafall__do_steps", "input": ["steps": [["tool": tool]], "say": "ok"]] }
        claude(steps("browser_read"))
        #expect(agent.isChecking)   // only looking
        #expect(await !Tools.call("do_steps", ["steps": [["tool": "browser_read"]], "say": ""]).text.contains("give your reply"))
        claude(steps("press_keys"))
        #expect(!agent.isChecking)
        _ = await Tools.call("do_steps", ["steps": [["tool": "press_keys", "args": ["keys": "cmd+n"]]], "say": "ok"])
        #expect(session.reply == "I wrote it." && agent.isFinished)
        agent.interrupt()

        // The turn ends with that reply, unless something is still open.
        func finish(_ tool: String, _ args: [String: Any], while busy: Bool = false) async -> ToolResult {
            agent.interrupt(); session.phase = .thinking; session.reply = nil
            agent.send("Write hi")
            if busy { agent.send("and bye") }
            return await Tools.call(tool, args)
        }
        /// What Claude Code is told when it asks, as set up in its settings, whether to go on.
        func goesOn(token: String = MCPServer.shared.token) async throws -> Bool? {
            var ask = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(MCPServer.shared.port)/turn-end")))
            (ask.httpMethod, ask.httpBody) = ("POST", Data(#"{"hook_event_name":"PostToolUse"}"#.utf8))
            ask.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, reply) = try await URLSession.shared.data(for: ask)
            guard (reply as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])["continue"] as? Bool ?? true
        }
        if MCPServer.shared.port == 0 { try MCPServer.shared.start() }
        #expect(try MCPServer.shared.turnEnd().contains(":\(MCPServer.shared.port)\\/turn-end"))
        let write: [[String: Any]] = [["tool": "type_text", "args": ["text": "hi"]]]
        #expect(await finish("do_steps", ["steps": write, "say": ""]).text.contains("give your reply along with them"))
        #expect(try await goesOn() == true)
        let done = await finish("do_steps", ["steps": write, "say": "I wrote it."])
        #expect(try await goesOn() == false)
        #expect(try await goesOn(token: "wrong") == nil)
        #expect(agent.isFinished && done.imageBase64 == nil && done.text.hasSuffix("This request is finished.") && session.reply == "I wrote it.")
        claude(["type": "text", "text": "Anything else?"])
        agent.handle(["type": "result"])
        #expect(session.reply == "I wrote it." && !agent.isChecking)
        _ = await finish("annotate", ["x": 1, "y": 1, "text": "Here.", "done": true])
        #expect(agent.isFinished && session.reply == "Here.")
        _ = await finish("do_steps", ["steps": write, "say": "I wrote it.", "look": false])
        #expect(agent.isFinished)
        for args in [["steps": write, "say": ""], ["steps": write, "say": "I wrote it.", "again": true], ["steps": [["tool": "no_such_tool"]], "say": "I wrote it."]] as [[String: Any]] {
            _ = await finish("do_steps", args)
            #expect(!agent.isFinished, "\(args)")
        }
        _ = await finish("do_steps", ["steps": write, "say": "I wrote it."], while: true)
        #expect(!agent.isFinished)   // the user added something, which Claude still has to do
        agent.interrupt(); session.phase = .thinking
        agent.send("Write hi and start Codex")
        for i in 0...1 { agent.handle(["type": "stream_event", "event": ["type": "content_block_start", "index": i, "content_block": ["type": "tool_use", "id": "t\(i)", "name": "mcp__aurafall__start_agents"]]]) }
        _ = await Tools.call("do_steps", ["steps": write, "say": "I wrote it."])
        #expect(!agent.isFinished)   // the other call may fail
        agent.handle(["type": "stream_event", "event": ["type": "message_start"]])
        agent.interrupt()
        agent.send("Send hi")
        _ = await Tools.call("confirm_action", ["description": "Send hi"])
        let sent = await Tools.call("do_steps", ["steps": write, "say": "I sent it."])
        #expect(!agent.isFinished && agent.isChecking && session.reply == "I sent it." && sent.imageBase64 != nil)
        // What was asked about happens the moment it is approved, and not at all otherwise.
        for answer in ["approved", "cancelled — the user stopped this action."] {
            mac = PretendMac()
            Tools.standIn = { name, args in name == "confirm_action" ? ToolResult(text: answer) : await mac.run(name, args) }
            let result = await finish("confirm_action", ["description": "Write hi", "steps": [["tool": "press_keys", "args": ["keys": "cmd+n"]]] + write, "say": "I wrote it."])
            let isApproved = answer == "approved"
            #expect(result.text.hasPrefix(answer) && mac.actions.isEmpty != isApproved && !agent.isFinished)   // Claude always checks
            #expect(session.reply == (isApproved ? "I wrote it." : nil) && (result.imageBase64 != nil) == isApproved)
        }
        Tools.standIn = { name, args in name == "screenshot" ? ToolResult(text: "Screen pixels unchanged.") : await mac.run(name, args) }
        let missed = await finish("do_steps", ["steps": write, "say": "I wrote it."])
        #expect(!agent.isFinished && missed.text.contains("Look at the result"))
        Tools.standIn = { name, _ in
            ToolResult(text: name == "screenshot" ? "Screen pixels unchanged." : "Verified.")
        }
        let edit = ["ui_set_value": ["index": 1, "text": "hi"] as [String: Any]]
        _ = await finish("do_steps", ["steps": [edit], "say": "Filled."])
        #expect(agent.isFinished)
        _ = await finish("do_steps", ["steps": [edit], "say": "Filled.", "look": true])
        #expect(!agent.isFinished)
        _ = await finish("do_steps", ["steps": [edit, ["ui_press": ["index": 2]]], "say": "Done."])
        #expect(!agent.isFinished)
    }

    /// Return sends in a chat, so a message with several lines must not go out in pieces.
    @MainActor @Test func messagesStayWhole() async throws {
        let mac = PretendMac()
        Tools.standIn = { await mac.run($0, $1) }
        defer { (Tools.standIn, Tools.lastTyped) = (nil, nil) }
        func type(_ text: String, in app: String) async {
            _ = await Tools.call("do_steps", ["look": false, "steps": [["tool": "open_app", "args": ["name": app]], ["tool": "type_text", "args": ["text": text]]]])
        }
        await type("What is this?\n\nExpected 15", in: "ChatGPT")
        #expect(mac.chats["ChatGPT"]?.asked.isEmpty == true && mac.chats["ChatGPT"]?.draft == "What is this?\n\nExpected 15")
        await type("\nReceived 5\n", in: "ChatGPT")
        #expect(mac.chats["ChatGPT"]?.asked.map(\.text) == ["What is this?\n\nExpected 15\nReceived 5"])
        await type("a\nb", in: "Notes")
        #expect(mac.notes == ["a\nb"] && !mac.actions.suffix(1).contains { $0.name == "press_keys" })
    }

    /// What Claude reads comes back as text, so no picture is taken on top.
    @MainActor @Test func readingNeedsNoPicture() async throws {
        let mac = PretendMac()
        Tools.standIn = { await mac.run($0, $1) }
        defer { Tools.standIn = nil }
        func pictures(_ extra: [String: Any] = [:], _ tools: String...) async -> Bool {
            await Tools.call("do_steps", extra.merging(["steps": tools.map { ["tool": $0] }]) { $1 }).imageBase64 != nil
        }
        #expect(await !pictures([:], "browser_reload", "browser_read"))
        Tools.standIn = { name, args in
            if name == "browser_form" { return ToolResult(text: "Ordered fields") }
            return await mac.run(name, args)
        }
        #expect(await !pictures([:], "browser_reload", "browser_form"))
        #expect(await pictures(["look": true], "browser_form"))
        #expect(await pictures([:], "browser_read", "browser_reload"))
        #expect(await pictures(["look": true], "browser_read"))
    }

    /// A pipe whose other end has gone must not keep calling back; that once kept a CPU core busy after every restart of Claude.
    @MainActor @Test func closedPipesFallSilent() async throws {
        let pipe = Pipe()
        var got = Data()
        Agent.follow(pipe) { got.append($0) }
        try pipe.fileHandleForWriting.write(contentsOf: Data("hello".utf8))
        #expect(await AppControl.waitUntil(3) { got == Data("hello".utf8) })
        try pipe.fileHandleForWriting.close()
        #expect(await AppControl.waitUntil(3) { pipe.fileHandleForReading.readabilityHandler == nil })
    }
}

/// Stands in for the Claude CLI: takes every request and never answers.
func makeSilentClaude() throws -> URL { try makeClaude("exec cat > /dev/null") }

func makeClaude(_ script: String) throws -> URL {
    signal(SIGPIPE, SIG_IGN)   // as the app does, or writing to one that has just stopped ends all tests
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("claude-\(UUID().uuidString)")
    try "#!/bin/sh\n\(script)\n".write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    return file
}

@MainActor @Test func newUsersGetTenSecondsToCancel() {
    #expect(AppSettings.shared.confirmSeconds == 10 && AppSettings.confirmRange.contains(10))
}
