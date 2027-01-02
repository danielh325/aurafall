import AppKit

/// Power-user tools: apps, windows, Dock, Spaces, menus, AX elements, and browsers.
@MainActor
enum PowerTools {
    private static let appArg = prop("string", "")   // both are explained once, in do_steps
    private static let browserArg = prop("string", "")
    private static let tabArgs: [String: [String: Any]] = [
        "tab": prop("integer", "1-based tab number from browser_tabs"),
        "window": prop("integer", "1-based window number from browser_tabs, default 1 (front)"),
        "browser": browserArg,
    ]

    static let definitions: [[String: Any]] = [
        tool("list_apps", "List running apps with bundle ids, which one is frontmost, and which are hidden."),
        tool("activate_app", "Bring a running app to the front (unhides it).", ["app": appArg], required: ["app"]),
        tool("hide_app", "Hide an app (like ⌘H).", ["app": appArg], required: ["app"]),
        tool("quit_app", "Quit an app gracefully (like ⌘Q; it may ask to save). force=true kills it without saving: only when the user asks, and only after confirm_action.", [
            "app": appArg, "force": prop("boolean", "force-quit; default false"),
        ], required: ["app"]),
        tool("list_windows", "List on-screen windows front to back: app, title, and bounds in screenshot pixels."),
        tool("window_action", "Manage a window via Accessibility. Actions: focus, next_window (go to the app's other window, even on another Space), minimize, restore, close, zoom, fullscreen, tile_left, tile_right, tile_top, tile_bottom, maximize, move_resize (needs x,y,width,height in screenshot pixels).", [
            "action": prop("string", "see description"), "app": appArg,
            "title": prop("string", "part of the window title; default is the app's focused window"),
            "x": prop("number", "move_resize: left in screenshot pixels"), "y": prop("number", "move_resize: top"),
            "width": prop("number", "move_resize: width in screenshot pixels"), "height": prop("number", "move_resize: height"),
        ], required: ["action"]),
        tool("click_dock_item", "Click a Dock item by its title (app, folder, Trash, Downloads) like a user would; menu=true opens its context menu (Quit, Show All Windows, Options) instead. Omit title to list Dock items.", [
            "title": prop("string", "Dock item title, e.g. 'Safari'"), "menu": prop("boolean", "open the context menu instead"),
        ]),
        tool("show_desktop", "Show the desktop (toggle)."),
        tool("mission_control", "Open Mission Control (all windows and Spaces). mode='app' shows only the front app's windows.", ["mode": prop("string", "all (default) | app")]),
        tool("switch_space", "Switch to the adjacent Space (⌃← / ⌃→).", ["direction": prop("string", "left | right")], required: ["direction"]),
        tool("spotlight", "Open Spotlight (⌘Space) and type a query. open=true also presses Return to open the top hit.", [
            "query": prop("string", "what to search"), "open": prop("boolean", "press Return after typing; default false"),
        ], required: ["query"]),
        tool("menu_select", "Choose a menu bar item by path, e.g. [\"File\",\"New Window\"] or [\"View\",\"Enter Full Screen\"]. Errors list the available titles.", [
            "path": ["type": "array", "items": ["type": "string"], "description": "menu titles from the menu bar down"],
            "app": appArg,
        ], required: ["path"]),
        tool("ui_tree", "List the UI elements of the app's focused window as `#N role \"name\" = \"value\" (disabled) @x,y` (center in screenshot pixels). Open menus, sheets, popovers and dialogs come first, then enabled controls, disabled controls, and text, in reading order. Act on them with ui_press / ui_set_value by #N; prefer this over coordinates.", [
            "app": appArg, "max_nodes": prop("integer", "default 150, max 400"),
        ]),
        tool("ui_press", "Press element #N from the latest element list (buttons, checkboxes, links, menu items, rows). Fails with stale_target if it moved or changed; then call ui_tree again. Falls back to clicking its center.", ["index": prop("integer", "the #N from ui_tree")], required: ["index"]),
        tool(PressWhenShown.toolName, "Press something by its name the moment it shows up in the front window. For what an earlier step brings up: a page's button, then one in the dialog it opens, then the next page's Next, all in the same do_steps without you looking in between. Only with words you are sure of; if it doesn't come up, you get a screenshot. It waits for the next one, so press what you already see with ui_press or click.", [
            "name": prop("string", "its exact words, with | between alternatives, e.g. 'Download|Download now'"),
            "seconds": prop("number", "longest wait, default 10, up to 120"),
        ], required: ["name"]),
        tool("ui_set_value", "Set the text of element #N from the latest element list (text fields, search fields, combo boxes) and verify it took. Use click + type_text if it refuses. Never for password fields.", [
            "index": prop("integer", "the #N from ui_tree"), "text": prop("string", ""),
        ], required: ["index", "text"]),
        tool("browser_tabs", "List browser windows and tabs ('*' = active) as window.tab, title, URL.", ["browser": browserArg]),
        tool("browser_navigate", "Open a URL in the browser, in the current tab or a new tab.", [
            "url": prop("string", "http(s) URL"), "new_tab": prop("boolean", "default false"),
            "close_after": prop("boolean", "true: a tab of its own that closes by itself when the job is done"), "browser": browserArg,
        ], required: ["url"]),
        tool("browser_switch_tab", "Switch to a tab.", tabArgs, required: ["tab"]),
        tool("browser_close_tab", "Close a tab.", tabArgs, required: ["tab"]),
        tool("browser_back", "Go back in the active tab.", ["browser": browserArg]),
        tool("browser_forward", "Go forward in the active tab.", ["browser": browserArg]),
        tool("browser_reload", "Reload the active tab.", ["browser": browserArg]),
        tool("browser_read", "Read the active tab's title, URL and visible text (trimmed to ~8k chars).", ["browser": browserArg]),
        tool("browser_form", "Read the current foreground page and ordered fields before filling them, including after navigation. No clicks."),
        tool("browser_fill", "Fill the current ordered controls once and verify. Only with a supplied browser form.", [
            "values": ["type": "array", "items": ["type": "string"]], "save": prop("boolean", "press Save draft only if explicitly requested"),
        ], required: ["values"]),
        tool("browser_run_js", "Run JavaScript in the active tab and return its result. Needs 'Allow JavaScript from Apple Events'; if off, fall back to keyboard/mouse.", [
            "script": prop("string", "JavaScript expression or statements; the last value is returned"), "browser": browserArg,
        ], required: ["script"]),
    ]

    /// State-changing tools: they yield to the human first and return a fresh screenshot.
    static let mutating: Set<String> = [
        "activate_app", "hide_app", "quit_app", "window_action", "click_dock_item", "show_desktop", "mission_control",
        "switch_space", "spotlight", "menu_select", "ui_press", PressWhenShown.toolName, "ui_set_value", "browser_navigate", "browser_switch_tab",
        "browser_close_tab", "browser_back", "browser_forward", "browser_reload", "browser_fill", "browser_run_js",
    ]

    static func dispatch(_ name: String, _ a: [String: Any]) async throws -> ToolResult {
        if name == "browser_form" { return try Agent.shared.inspectForm() }
        if name == "browser_fill" { return try await Agent.shared.fillForm(a) }
        if name.hasPrefix("browser_") { return try await browser(name, a) }
        let session = Session.shared
        switch name {
        case "list_apps":
            return ToolResult(text: AppControl.listApps())
        case "activate_app":
            let app = try AppControl.find(try Tools.string(a, "app"))
            guard await AppControl.bringForward(app) else { throw ToolError.failed("\(app.localizedName ?? "App") didn't come to the front") }
            return try await Tools.actionResult("Activated \(app.localizedName ?? "app").", verified: true)
        case "hide_app":
            let app = try AppControl.find(try Tools.string(a, "app"))
            app.hide()
            return try await Tools.actionResult("Hid \(app.localizedName ?? "app").")
        case "quit_app":
            session.phase = .acting("Quitting app")
            return try await Tools.actionResult(try AppControl.quit(try Tools.string(a, "app"), force: a["force"] as? Bool ?? false))
        case "list_windows":
            return ToolResult(text: AppControl.listWindows(mapping: try await mapping()))
        case "window_action":
            return try await windowAction(a)
        case "click_dock_item":
            guard let title = a["title"] as? String, !title.isEmpty else {
                return ToolResult(text: "Dock items: " + (try AXTree.dockTitles()).joined(separator: ", "))
            }
            try AXTree.clickDock(title, menu: a["menu"] as? Bool ?? false)
            return try await Tools.actionResult("Clicked Dock item \(title).")
        case "show_desktop":
            try AppControl.missionControl("1")
            return try await Tools.actionResult("Toggled Show Desktop.")
        case "mission_control":
            try AppControl.missionControl((a["mode"] as? String) == "app" ? "2" : nil)
            return try await Tools.actionResult("Opened Mission Control. Press escape to leave.")
        case "switch_space":
            let dir = try Tools.string(a, "direction").lowercased()
            guard dir == "left" || dir == "right" else { throw ToolError.invalid("direction must be left or right") }
            ComputerControl.shared.press(code: dir == "left" ? 123 : 124, flags: [.maskControl, .maskSecondaryFn, .maskNumericPad])
            try? await Task.sleep(for: .milliseconds(700))   // Space slide animation
            return try await Tools.actionResult("Switched Space \(dir).")
        case "spotlight":
            return try await spotlight(a)
        case "menu_select":
            let path = try menuPath(a["path"])
            try AXTree.menuSelect(app: try AppControl.find(a["app"] as? String), path: path)
            return try await Tools.actionResult("Chose \(path.joined(separator: " › ")).")
        case "ui_tree":
            let limit = min(400, max(20, Tools.int(a["max_nodes"]) ?? UIElementRules.defaultLimit))
            let app = try AppControl.find(a["app"] as? String)
            return ToolResult(text: try AXTree.tree(app: app, mapping: try await mapping(), maxNodes: limit))
        case "ui_press":
            guard let index = Tools.int(a["index"]) else { throw ToolError.invalid("Missing 'index'") }
            if let center = try await AXTree.press(index) { try await ComputerControl.shared.click(at: center) }
            PressWhenShown.last?.point = AXTree.used
            return try await Tools.actionResult("Pressed #\(index).")
        case PressWhenShown.toolName:
            let name = try Tools.string(a, "name")
            let took = try await PressWhenShown.run(name, seconds: Tools.double(a["seconds"]), in: .front())
            return try await Tools.actionResult("Pressed after \(String(format: "%.1f", took)) s.")
        case "ui_set_value":
            guard let index = Tools.int(a["index"]) else { throw ToolError.invalid("Missing 'index'") }
            session.phase = .acting("Typing")
            try await AXTree.setValue(index, a["text"] as? String ?? "")
            return try await Tools.actionResult("Set #\(index) and verified the value.", verified: true)
        default:
            throw ToolError.invalid("Unknown tool \(name)")
        }
    }

    private static func mapping() async throws -> ScreenMapping {
        if let m = ScreenCapture.shared.mapping { return m }
        return try await ScreenCapture.shared.capture().mapping
    }

    static func menuPath(_ raw: Any?) throws -> [String] {
        let parts: [String]
        if let arr = raw as? [Any] { parts = arr.compactMap { $0 as? String } }
        else if let s = raw as? String { parts = s.components(separatedBy: CharacterSet(charactersIn: ">›/")) }
        else { parts = [] }
        let clean = parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !clean.isEmpty else { throw ToolError.invalid("path must be a list of menu titles, e.g. [\"File\",\"New Window\"]") }
        return clean
    }

    private static func windowAction(_ a: [String: Any]) async throws -> ToolResult {
        let action = try Tools.string(a, "action").lowercased()
        let app = try AppControl.find(a["app"] as? String)
        if action == "next_window" { return try await Tools.actionResult(try await AppControl.otherWindow(of: app)) }
        var frame: CGRect?
        if let x = Tools.double(a["x"]), let y = Tools.double(a["y"]), let w = Tools.double(a["width"]), let h = Tools.double(a["height"]) {
            let m = try await mapping()
            let p1 = m.toScreen(x: x, y: y), p2 = m.toScreen(x: x + w, y: y + h)
            frame = CGRect(x: p1.x, y: p1.y, width: p2.x - p1.x, height: p2.y - p1.y)
        }
        Session.shared.phase = .acting("Arranging windows")
        return try await Tools.actionResult(try AppControl.windowAction(app: app, title: a["title"] as? String, action: action, frame: frame))
    }

    private static func spotlight(_ a: [String: Any]) async throws -> ToolResult {
        let control = ComputerControl.shared, query = try Tools.string(a, "query")
        Session.shared.phase = .acting("Searching")
        try await openSearch(press: { try control.press($0) }, panel: {
            let app = await Typist.look().app
            return app.isEmpty || app == NSWorkspace.shared.frontmostApplication?.bundleIdentifier ? nil : app
        }, isShowing: {
            let spotlight = NSRunningApplication.runningApplications(withBundleIdentifier: spotlightID).map(\.processIdentifier)
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            return windows.contains { spotlight.contains($0[kCGWindowOwnerPID as String] as? pid_t ?? -1) }
        })
        try await control.type(query)
        if a["open"] as? Bool == true {
            try? await Task.sleep(for: .milliseconds(600))   // let results populate
            try control.press("return")
        }
        return try await Tools.actionResult("Spotlight search typed.")
    }

    private static let spotlightID = "com.apple.Spotlight"

    /// Opens the Mac's search and waits until it has the keyboard. Otherwise the words and Return would go to the app in front, and a chat would send them.
    /// `panel` is the app that has the keyboard without being the one in front.
    static func openSearch(press: (String) throws -> Void, panel: () async -> String?, isShowing: () -> Bool, patience: Duration = .seconds(1)) async throws {
        let before = await panel()
        if before == spotlightID { return try press("cmd+a") }   // still open, and ⌘Space would close it
        try press("cmd+space")
        let end = ContinuousClock.now + patience
        while ContinuousClock.now < end {
            if let now = await panel(), now == spotlightID || now != before { return }   // some use another app for this
            try await Task.sleep(for: .milliseconds(50))
        }
        guard isShowing() else { throw ToolError.failed("Not done: the Mac's search didn't open. Open the app with open_app instead, or look at a screenshot.") }
    }

    private static func browser(_ name: String, _ a: [String: Any]) async throws -> ToolResult {
        let b = try BrowserControl.resolve(a["browser"] as? String)
        let window = max(1, Tools.int(a["window"]) ?? 1)
        func tabIndex() throws -> Int {
            guard let t = Tools.int(a["tab"]), t >= 1 else { throw ToolError.invalid("Missing 'tab' (1-based)") }
            return t
        }
        switch name {
        case "browser_tabs":
            let out = try BrowserControl.run(BrowserScript.listTabs(b), browser: b)
            return ToolResult(text: "\(b.name) tabs (window.tab, title, URL; * = active):\n" + (out.isEmpty ? "(no windows)" : out))
        case "browser_navigate":
            let raw = try Tools.string(a, "url")
            let urlString = raw.contains("://") ? raw : "https://" + raw
            guard let url = URL(string: urlString), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                throw ToolError.invalid("Only http(s) URLs are allowed")
            }
            Session.shared.phase = .acting("Opening page")
            if a["close_after"] as? Bool == true {
                try OwnTabs.open(url, in: b)
            } else {
                // A page that stays must not land in a tab that closes at the end.
                let newTab = a["new_tab"] as? Bool ?? false || OwnTabs.pages.contains { $0.browser == b }
                try BrowserControl.run(BrowserScript.navigate(b, url: url.absoluteString, newTab: newTab), browser: b)
            }
            let loaded = try await BrowserControl.waitForPage(b)
            return try await Tools.actionResult("Navigated \(b.name) to \(url.absoluteString).", verified: loaded)
        case "browser_switch_tab":
            try BrowserControl.run(BrowserScript.switchTab(b, window: window, tab: try tabIndex()), browser: b)
            return try await Tools.actionResult("Switched tab.")
        case "browser_close_tab":
            try BrowserControl.run(BrowserScript.closeTab(b, window: window, tab: try tabIndex()), browser: b)
            return try await Tools.actionResult("Closed tab.")
        case "browser_back", "browser_forward", "browser_reload":
            let combo = ["browser_back": "cmd+[", "browser_forward": "cmd+]", "browser_reload": "cmd+r"][name]!
            try await BrowserControl.keyCommand(b, combo)
            let loaded = try await BrowserControl.waitForPage(b)
            return try await Tools.actionResult("\(name.replacingOccurrences(of: "browser_", with: "").capitalized) in \(b.name).", verified: loaded)
        case "browser_read":
            let text = try BrowserControl.run(BrowserScript.readPage(b), browser: b)
            return ToolResult(text: BrowserControl.truncate(text))
        case "browser_run_js":
            Session.shared.phase = .acting("Running script")
            let out = try BrowserControl.run(BrowserScript.runJS(b, try Tools.string(a, "script")), browser: b)
            return try await Tools.actionResult("JS result: " + BrowserControl.truncate(out, 4000))
        default:
            throw ToolError.invalid("Unknown tool \(name)")
        }
    }
}
