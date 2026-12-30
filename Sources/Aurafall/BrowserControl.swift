import AppKit

/// Browsers we can script with AppleScript. Chrome-family browsers share one dictionary.
enum Browser: String, CaseIterable {
    case safari = "com.apple.Safari"
    case chrome = "com.google.Chrome"
    case arc = "company.thebrowser.Browser"
    case edge = "com.microsoft.edgemac"
    case brave = "com.brave.Browser"

    var name: String {
        switch self {
        case .safari: "Safari"
        case .chrome: "Google Chrome"
        case .arc: "Arc"
        case .edge: "Microsoft Edge"
        case .brave: "Brave Browser"
        }
    }

    var isSafari: Bool { self == .safari }

    static var isFront: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier.flatMap(Browser.init(rawValue:)) != nil }

    /// Picks the browser to drive: an explicit name wins, then the frontmost app, then the first running one.
    static func pick(requested: String?, frontmost: String?, running: [String]) -> Browser? {
        if let requested, !requested.isEmpty {
            let r = requested.lowercased()
            return allCases.first { $0.rawValue.lowercased() == r || $0.name.lowercased().contains(r) }
        }
        if let front = frontmost.flatMap(Browser.init(rawValue:)) { return front }
        return allCases.first { running.contains($0.rawValue) }
    }
}

/// Pure AppleScript source builders (unit-tested) for each browser action.
enum BrowserScript {
    /// Escapes text for use inside an AppleScript double-quoted string literal.
    static func quote(_ s: String) -> String {
        var out = "\""
        for ch in s {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.append(ch)
            }
        }
        return out + "\""
    }

    /// Seconds the browser may take for each thing asked of it. A page that shows a dialog doesn't answer at all, and without this the whole app would stand still for two minutes.
    private static let patience = 10
    private static func tell(_ b: Browser, _ body: String) -> String {
        "with timeout of \(patience) seconds\ntell application id \(quote(b.rawValue))\n\(body)\nend tell\nend timeout"
    }

    private static func activeTab(_ b: Browser) -> String { b.isSafari ? "current tab" : "active tab" }
    private static func tabTitle(_ b: Browser) -> String { b.isSafari ? "name" : "title" }

    /// The address of the page that is open in the front window.
    static func openPage(_ b: Browser) -> String { tell(b, "return (URL of \(activeTab(b)) of front window) as text") }

    static func listTabs(_ b: Browser) -> String {
        tell(b, """
        set out to ""
        set wi to 0
        repeat with w in windows
          set wi to wi + 1
          try
            set act to \(activeTab(b)) of w
            set ti to 0
            repeat with t in tabs of w
              set ti to ti + 1
              set mark to " "
              if (contents of t) is equal to act then set mark to "*"
              set out to out & mark & wi & "." & ti & tab & (\(tabTitle(b)) of t) & tab & (URL of t) & linefeed
            end repeat
          end try
        end repeat
        return out
        """)
    }

    static func navigate(_ b: Browser, url: String, newTab: Bool) -> String {
        let u = quote(url)
        let body: String
        if b.isSafari {
            body = """
            activate
            if (count of windows) is 0 then
              make new document with properties {URL:\(u)}
            else if \(newTab) then
              tell front window to set current tab to (make new tab with properties {URL:\(u)})
            else
              set URL of current tab of front window to \(u)
            end if
            """
        } else {
            body = """
            activate
            if (count of windows) is 0 then make new window
            if \(newTab) then
              tell front window to make new tab with properties {URL:\(u)}
            else
              set URL of active tab of front window to \(u)
            end if
            """
        }
        return tell(b, body)
    }

    static func switchTab(_ b: Browser, window: Int, tab: Int) -> String {
        let body = b.isSafari
            ? "activate\nset current tab of window \(window) to tab \(tab) of window \(window)\nset index of window \(window) to 1"
            : "activate\nset active tab index of window \(window) to \(tab)\nset index of window \(window) to 1"
        return tell(b, body)
    }

    /// For `TabReuse.read`: a line for each tab, asked for a window at a time, which is much faster with many tabs. "!" stands for a window that couldn't be read.
    /// In a browser's script the word `tab` means one of its tabs, so the character between the parts is written as its number.
    static func quickTabs(_ b: Browser) -> String {
        tell(b, """
        set out to ""
        set sep to character id 9
        set wi to 0
        repeat with w in windows
          set wi to wi + 1
          try
            set us to URL of every tab of w
            set ns to \(tabTitle(b)) of every tab of w
            set ai to 0
            try
              set ai to \(b.isSafari ? "index of current tab" : "active tab index") of w
            end try
            repeat with ti from 1 to count of us
              set mark to " "
              if ti is ai then set mark to "*"
              set u to item ti of us
              if u is missing value then set u to ""
              set out to out & mark & wi & "." & ti & sep & (item ti of ns) & sep & u & linefeed
            end repeat
          on error
            set out to out & "!" & linefeed
          end try
        end repeat
        return out
        """)
    }

    /// The address of the tab in front.
    static func address(_ b: Browser) -> String { tell(b, "return URL of \(activeTab(b)) of front window") }

    static func closeTab(_ b: Browser, window: Int, tab: Int) -> String {
        tell(b, "close tab \(tab) of window \(window)")
    }

    /// Chrome-family only; Safari's dictionary has no loading state.
    static func isLoading(_ b: Browser) -> String { tell(b, "return (loading of active tab of front window) as text") }

    static func runJS(_ b: Browser, _ js: String) -> String {
        let body = b.isSafari
            ? "do JavaScript \(quote(js)) in current tab of front window"
            : "execute active tab of front window javascript \(quote(js))"
        return tell(b, body)
    }

    /// Safari exposes the page text directly (no JS permission needed); Chrome-family needs JS.
    static func readPage(_ b: Browser) -> String {
        if b.isSafari {
            return tell(b, "set t to current tab of front window\nreturn (name of t) & linefeed & (URL of t) & linefeed & linefeed & (text of t)")
        }
        return runJS(b, readJS)
    }

    static let readJS = "document.title + '\\n' + location.href + '\\n\\n' + (document.body ? document.body.innerText : '')"

    /// Maps AppleScript failures to guidance the model can act on.
    static func explain(_ message: String, number: Int, browser: Browser) -> String {
        if number == -1743 || message.localizedCaseInsensitiveContains("not authorized") {
            return "macOS blocked \(AppName.current) from controlling \(browser.name). Ask the user to allow it in System Settings › Privacy & Security › Automation, or fall back to keyboard/mouse."
        }
        if number == -1712 {   // it took too long
            return "\(browser.name) didn't answer in time. The page may be showing a dialog: look at a screenshot and answer that first."
        }
        let lower = message.lowercased()
        if lower.contains("javascript") && (lower.contains("allow") || lower.contains("turned off") || lower.contains("enable")) {
            let where_ = browser.isSafari
                ? "Safari › Settings › Advanced › Show features for web developers, then Develop › Allow JavaScript from Apple Events"
                : "\(browser.name) › View › Developer › Allow JavaScript from Apple Events"
            return "JavaScript from Apple Events is off in \(browser.name) (\(where_)). Do not ask the user to change it unless needed; fall back to keyboard/mouse and screenshots."
        }
        return "\(browser.name) script failed: \(message)"
    }
}

@MainActor
enum BrowserControl {
    nonisolated static let readLimit = 8000

    static func resolve(_ requested: String?) throws -> Browser {
        let ws = NSWorkspace.shared
        let running = ws.runningApplications.compactMap(\.bundleIdentifier)
        guard let b = Browser.pick(requested: requested, frontmost: ws.frontmostApplication?.bundleIdentifier, running: running) else {
            throw ToolError.invalid(requested.map { "Unknown browser '\($0)'. Supported: Safari, Chrome, Arc, Edge, Brave." }
                ?? "No supported browser is running. Open one with open_app (Safari, Google Chrome, Arc, Microsoft Edge, Brave Browser).")
        }
        return b
    }

    @discardableResult
    static func run(_ source: String, browser: Browser) throws -> String {
        // AppleScript can't choose between two copies of a browser (say, one started by an automation tool) and may reach the wrong one.
        guard NSRunningApplication.runningApplications(withBundleIdentifier: browser.rawValue).count < 2 else {
            throw ToolError.failed("Two copies of \(browser.name) are running, so browser_* tools could reach the wrong one. Use the keyboard (cmd+l then type a URL, cmd+t, ctrl+tab, cmd+1 to cmd+9), ui_tree and screenshots instead, and window_action next_window to change windows.")
        }
        guard let script = NSAppleScript(source: source) else { throw ToolError.failed("Could not build AppleScript") }
        var err: NSDictionary?
        let result = script.executeAndReturnError(&err)
        if let err {
            let msg = err[NSAppleScript.errorMessage] as? String ?? "unknown error"
            let num = (err[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
            throw ToolError.failed(BrowserScript.explain(msg, number: num, browser: browser))
        }
        return result.stringValue ?? ""
    }

    nonisolated static func truncate(_ s: String, _ limit: Int = readLimit) -> String {
        s.count <= limit ? s : String(s.prefix(limit)) + "\n…[truncated \(s.count - limit) chars]"
    }

    /// Returns as soon as the page has loaded where the browser can say so, else after a fixed wait.
    static func waitForPage(_ b: Browser) async throws -> Bool {
        try await Task.sleep(for: .milliseconds(150))   // let the navigation start
        guard !b.isSafari else {
            try await Task.sleep(for: .milliseconds(650))
            return false
        }
        let source = BrowserScript.isLoading(b)
        let end = ContinuousClock.now + .seconds(2.5)
        var sawLoading = false
        repeat {
            if Tools.isStopped { throw CancellationError() }
            switch try? run(source, browser: b) {
            case "false": return sawLoading
            case "true": sawLoading = true
            default:
                try await Task.sleep(for: .milliseconds(650))
                return false
            }
            try await Task.sleep(for: .milliseconds(30))
        } while ContinuousClock.now < end
        return false
    }

    /// Back/forward/reload use the standard shortcuts, which every supported browser honours without extra permissions.
    static func keyCommand(_ b: Browser, _ combo: String) async throws {
        let app = try AppControl.find(b.rawValue)
        guard await AppControl.bringForward(app) else { throw ToolError.failed("\(b.name) didn't come to the front") }
        try ComputerControl.shared.press(combo)
    }
}
