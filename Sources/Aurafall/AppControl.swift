import AppKit
import ApplicationServices

/// How an open_app target should be resolved.
enum AppTarget: Equatable {
    case path(String), page(URL), bundleID(String), name(String)

    static func classify(_ raw: String) -> AppTarget {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("/") || s.hasPrefix("~") { return .path((s as NSString).expandingTildeInPath) }
        if let url = URL(string: s), ["http", "https"].contains(url.scheme?.lowercased() ?? "") { return .page(url) }
        // Reverse-DNS like com.apple.Safari: dots, no spaces, and not just "Foo.app".
        let parts = s.split(separator: ".")
        if parts.count >= 3, !s.contains(" "), !s.lowercased().hasSuffix(".app") { return .bundleID(s) }
        return .name(s)
    }
}

/// Pure window-tiling math in global top-left coordinates.
enum WindowLayout {
    static func frame(_ placement: String, in visible: CGRect) -> CGRect? {
        let halfW = (visible.width / 2).rounded(.down), halfH = (visible.height / 2).rounded(.down)
        switch placement {
        case "tile_left": return CGRect(x: visible.minX, y: visible.minY, width: halfW, height: visible.height)
        case "tile_right": return CGRect(x: visible.minX + halfW, y: visible.minY, width: visible.width - halfW, height: visible.height)
        case "tile_top": return CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: halfH)
        case "tile_bottom": return CGRect(x: visible.minX, y: visible.minY + halfH, width: visible.width, height: visible.height - halfH)
        case "maximize": return visible
        default: return nil
        }
    }

    /// Some apps can't get as narrow as half the screen, and terminals only fit whole letters.
    static func isAt(_ place: CGRect, _ window: CGRect) -> Bool {
        abs(window.minX - place.minX) <= 2 && window.width < place.width * 1.5
    }

    /// NSScreen rects are bottom-left based; AX/CG use top-left from the primary display.
    static func topLeft(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
}

@MainActor
enum AppControl {
    static var ownPID: pid_t { ProcessInfo.processInfo.processIdentifier }

    static func regularApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != ownPID }
    }

    static func listApps() -> String {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let lines = regularApps().map { app -> String in
            var flags: [String] = []
            if app.processIdentifier == front { flags.append("frontmost") }
            if app.isHidden { flags.append("hidden") }
            let tag = flags.isEmpty ? "" : " [\(flags.joined(separator: ", "))]"
            return "- \(app.localizedName ?? "?") (\(app.bundleIdentifier ?? "no bundle id"))\(tag)"
        }
        return "Running apps:\n" + lines.joined(separator: "\n")
    }

    /// Finds a running app by name or bundle id (case-insensitive).
    static func find(_ query: String?) throws -> NSRunningApplication {
        guard let query, !query.isEmpty else {
            guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID else {
                throw ToolError.invalid("No frontmost app; pass 'app'")
            }
            return front
        }
        let q = query.lowercased().replacingOccurrences(of: ".app", with: "")
        let apps = regularApps()
        let exact = apps.filter { $0.localizedName?.lowercased() == q || $0.bundleIdentifier?.lowercased() == q }
        if let match = exact.first(where: \.isActive) ?? exact.first { return match }   // two copies can run: prefer the one in use
        let names = apps.map { (name: $0.localizedName, file: $0.bundleURL?.deletingPathExtension().lastPathComponent) }
        if let i = inexact(q, among: names, installed: installedName(q)) { return apps[i] }
        throw ToolError.invalid("'\(query)' is not running. Use list_apps to see running apps.")
    }

    /// An app that only has the word in its name, such as Adobe Photoshop 2026 for "Photoshop". If one is installed under the very name, nothing else will do: "Calendar" isn't Notion Calendar.
    static func inexact(_ query: String, among running: [(name: String?, file: String?)], installed: String?) -> Int? {
        if let installed { return running.firstIndex { $0.name == installed || $0.file == installed } }
        return running.firstIndex { $0.name?.lowercased().contains(query) == true }
    }

    static func quit(_ query: String, force: Bool) throws -> String {
        let app = try find(query)
        let name = app.localizedName ?? query
        let ok = force ? app.forceTerminate() : app.terminate()
        guard ok else { throw ToolError.failed("\(name) refused to quit") }
        return force ? "Force-quit \(name)." : "Asked \(name) to quit (it may show a save dialog)."
    }

    private static var beingOpened: [String: Task<Void, Error>] = [:]

    /// Asked again while an app is still launching, it waits for that launch: a second one could give it two windows.
    static func open(_ target: String) async throws {
        if let launch = beingOpened[target] { return try await launch.value }
        let launch = Task { try await launchOrActivate(target) }
        beingOpened[target] = launch
        defer { beingOpened[target] = nil }
        try await launch.value
    }

    private static func launchOrActivate(_ target: String) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let ws = NSWorkspace.shared
        let app: NSRunningApplication
        let before = Set(ws.runningApplications.map(\.processIdentifier))
        switch AppTarget.classify(target) {
        case .path(let p):
            let url = URL(fileURLWithPath: p)
            guard FileManager.default.fileExists(atPath: p) else { throw ToolError.invalid("No file at \(p)") }
            if p.hasSuffix(".app") {
                app = try await ws.openApplication(at: url, configuration: config)
            } else {
                app = try await ws.open(url, configuration: config)
            }
        case .page(let url):
            app = try await ws.open(url, configuration: config)
        case .bundleID(let id):
            guard let url = ws.urlForApplication(withBundleIdentifier: id) else { throw ToolError.invalid("No app with bundle id \(id)") }
            app = try await ws.openApplication(at: url, configuration: config)
        case .name(let name):
            if let running = try? find(name) {
                guard await bringForward(running) else { throw ToolError.failed("\(name) is running but didn't come to the front") }
                return
            } else {
                app = try await ws.openApplication(at: try locate(installedName(name) ?? name), configuration: config)
            }
        }
        let launched = !before.contains(app.processIdentifier)
        let ready = await Readiness.wait(for: app, seconds: launched ? 2 : 0.6) { isFront(app) && hasWindow(app) }
        if launched, ready { try? await Task.sleep(for: .milliseconds(200)) }   // a brand-new window needs a beat to take keys
    }

    /// Brings a running app to the front with a window showing, and checks that it worked: macOS can ignore a plain activate().
    static func bringForward(_ app: NSRunningApplication) async -> Bool {
        app.unhide(); app.activate()
        if await Readiness.wait(for: app, seconds: 0.4, until: { isFront(app) && hasWindow(app) }) { return true }
        AXUIElementSetAttributeValue(AX.app(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if await Readiness.wait(for: app, seconds: 0.3, until: { isFront(app) && hasWindow(app) }) { return true }
        // Like clicking its Dock icon, which also reopens a closed window. Skipped when two copies run: it could pick the other one.
        if instances(app).count == 1, let url = app.bundleURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
        return await waitUntil(1) { isFront(app) }
    }

    /// Every running copy of this app.
    static func instances(_ app: NSRunningApplication) -> [NSRunningApplication] {
        guard let id = app.bundleIdentifier else { return [app] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
    }

    /// Polls for a condition instead of sleeping a fixed time; false if it never came true.
    @discardableResult
    static func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return true
    }

    static func isFront(_ app: NSRunningApplication) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    private static func hasWindow(_ app: NSRunningApplication) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { $0[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier && $0[kCGWindowLayer as String] as? Int == 0 }
    }

    private static let appFolders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                                     NSHomeDirectory() + "/Applications"]
    /// Mostly parts of macOS that have nothing to show, such as "ControlCenter" and "Dock".
    private static let systemFolder = "/System/Library/CoreServices"

    private static var diskNames: (until: ContinuousClock.Instant, names: [String])?

    /// The installed or running app a person clearly means by this name, or nil.
    static func installedName(_ name: String) -> String? {
        if let cached = diskNames, cached.until > .now {
            return bestName(name, among: regularApps().compactMap(\.localizedName) + cached.names)
        }
        let onDisk = appFolders.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
            .filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
        diskNames = (.now + .seconds(5), onDisk)
        return bestName(name, among: regularApps().compactMap(\.localizedName) + onDisk)
    }

    private static let nicknames = ["vscode": "visualstudiocode", "code": "visualstudiocode", "settings": "systemsettings"]
    /// People leave these out.
    private static let makers = ["google", "microsoft", "adobe"]
    private static func joined(_ name: String) -> String { name.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// The exact name, give or take spaces ("chat GPT") and its maker ("chrome" → "Google Chrome").
    /// Not any other last word: "show me the desktop" isn't about GitHub Desktop, nor "the time" about Screen Time.
    static func bestName(_ name: String, among names: [String]) -> String? {
        let q = name.lowercased(), said = joined(q)
        if let exact = names.first(where: { $0.lowercased() == q }) { return exact }
        guard !said.isEmpty else { return nil }
        return ([nicknames[said] ?? said] + makers.map { $0 + said }).lazy.compactMap { full in names.first { joined($0) == full } }.first
    }

    private static func locate(_ name: String) throws -> URL {
        let dirs = appFolders + [systemFolder]
        let target = name.hasSuffix(".app") ? name : name + ".app"
        let fm = FileManager.default
        if let url = dirs.map({ URL(fileURLWithPath: $0).appendingPathComponent(target) }).first(where: { fm.fileExists(atPath: $0.path) }) {
            return url
        }
        // Case-insensitive match, e.g. "chrome" → "Google Chrome.app".
        let q = name.lowercased().replacingOccurrences(of: ".app", with: "")
        for dir in dirs {
            let items = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
            if let hit = items.first(where: { $0.hasSuffix(".app") && $0.lowercased().contains(q) }) {
                return URL(fileURLWithPath: dir).appendingPathComponent(hit)
            }
        }
        throw ToolError.invalid("App '\(name)' not found. Try a bundle id (com.example.App) or a full path.")
    }

    // MARK: Windows

    static func listWindows(mapping: ScreenMapping) -> String {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let infos = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] ?? []
        let lines = infos.compactMap { w -> String? in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? pid_t) != ownPID,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.width > 40, r.height > 40 else { return nil }
            let owner = w[kCGWindowOwnerName as String] as? String ?? "?"
            let title = w[kCGWindowName as String] as? String ?? ""
            let a = mapping.toImage(r.origin), z = mapping.toImage(CGPoint(x: r.maxX, y: r.maxY))
            let onShot = mapping.displayBounds.intersects(r) ? "" : " (other display)"
            return "- \(owner): \"\(title)\" x=\(Int(a.x)) y=\(Int(a.y)) w=\(Int(z.x - a.x)) h=\(Int(z.y - a.y))\(onShot)"
        }
        return "On-screen windows, front to back (screenshot pixels):\n" + lines.joined(separator: "\n")
    }

    struct WindowInfo: Equatable {
        let id: Int, pid: pid_t, app: String, title: String, frame: CGRect, onScreen: Bool
    }

    /// Real windows, front to back, including ones minimized or on other Spaces (`onScreen` false).
    static func allWindows() -> [WindowInfo] {
        func list(_ option: CGWindowListOption) -> [[String: Any]] {
            CGWindowListCopyWindowInfo([option, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        }
        // Only the on-screen list is documented as front to back, so it goes first.
        let here = list(.optionOnScreenOnly), hereIDs = Set(here.compactMap { $0[kCGWindowNumber as String] as? Int })
        let away = list(.optionAll).filter { !hereIDs.contains($0[kCGWindowNumber as String] as? Int ?? -1) }
        return (here + away).compactMap { w in
            guard w[kCGWindowLayer as String] as? Int == 0, let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let id = w[kCGWindowNumber as String] as? Int, let title = w[kCGWindowName as String] as? String, !title.isEmpty,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b),
                  r.width > 200, r.height > 150 else { return nil }
            return WindowInfo(id: id, pid: pid, app: w[kCGWindowOwnerName as String] as? String ?? "?", title: title, frame: r,
                              onScreen: hereIDs.contains(id))
        }
    }

    /// Where this app's front window is, which can be a dialog or an open menu, but not a tooltip.
    static func frontFrame(of pid: pid_t) -> CGRect? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.lazy.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid }.compactMap {
            ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
        }.first { $0.height > 40 }
    }

    /// The app that would get a click here.
    static func owner(at p: CGPoint) -> pid_t? {
        let point = CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.height ?? 0) - p.y)
        let window = CGWindowID(NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0))
        return (CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]])?.first?[kCGWindowOwnerPID as String] as? pid_t
    }

    /// Lines telling Claude what is open, so "the other window" or "that app" makes sense without looking around.
    static func describe(_ windows: [WindowInfo], limit: Int = 8) -> String {
        func names(_ list: [WindowInfo]) -> String { list.prefix(limit).map { "\($0.app): \"\($0.title.prefix(60))\"" }.joined(separator: "; ") }
        let here = windows.filter(\.onScreen), away = windows.filter { !$0.onScreen }
        return [here.isEmpty ? nil : "Windows here, front to back: \(names(here)).",
                away.isEmpty ? nil : "Minimized or on other Spaces: \(names(away))."].compactMap { $0 }.joined(separator: " ")
    }

    /// The window after `current` in a stable order, wrapping round; nil when there is no other.
    static func next(after current: Int?, in windows: [WindowInfo]) -> WindowInfo? {
        let others = windows.filter { $0.id != current }.sorted { $0.id < $1.id }
        return others.first { $0.id > (current ?? 0) } ?? others.first
    }

    /// Switches to another window of the app (every copy of it), wherever that window is.
    static func otherWindow(of app: NSRunningApplication) async throws -> String {
        let pids = Set(instances(app).map(\.processIdentifier))
        let windows = allWindows().filter { pids.contains($0.pid) }
        let name = app.localizedName ?? "App"
        let current = pids.contains(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1) ? windows.first(where: \.onScreen)?.id : nil
        guard let target = next(after: current, in: windows), let owner = NSRunningApplication(processIdentifier: target.pid) else {
            throw ToolError.failed("\(name) has no other window")
        }
        try AX.ensureTrusted()
        func same(_ title: String?) -> Bool {
            guard let title, title.count > 2 else { return false }
            return target.title.contains(title) || title.contains(target.title)
        }
        let appEl = AX.app(target.pid)
        if let win = ((AX.attr(appEl, kAXWindowsAttribute) as? [AXUIElement]) ?? []).first(where: { same(AX.string($0, kAXTitleAttribute)) }) {
            AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementPerformAction(win, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
        } else if let bar = AX.element(appEl, kAXMenuBarAttribute),   // on another Space: only the Window menu lists it
                  let menu = AX.children(bar).first(where: { AX.matches($0, "Window") }),
                  let item = AX.children(menu).flatMap(AX.children).first(where: { same(AX.string($0, kAXTitleAttribute)) }) {
            AX.press(item)
        } else {
            throw ToolError.failed("Couldn't reach \(name)'s other window")
        }
        _ = await bringForward(owner)
        guard await waitUntil(1.2, { isFront(owner) && allWindows().first(where: { $0.pid == target.pid && $0.onScreen })?.id == target.id }) else {
            throw ToolError.failed("\(name)'s other window didn't come to the front")
        }
        return "Switched to \(target.title.prefix(50))."
    }

    static func window(app: NSRunningApplication, title: String?) throws -> AXUIElement {
        try AX.ensureTrusted()
        let appEl = AX.app(app.processIdentifier)
        if let title, !title.isEmpty {
            let wins = (AX.attr(appEl, kAXWindowsAttribute) as? [AXUIElement]) ?? []
            guard let w = wins.first(where: { (AX.string($0, kAXTitleAttribute) ?? "").localizedCaseInsensitiveContains(title) }) else {
                throw ToolError.invalid("No \(app.localizedName ?? "") window titled '\(title)'")
            }
            return w
        }
        guard let w = AX.element(appEl, kAXFocusedWindowAttribute) ?? AX.element(appEl, kAXMainWindowAttribute) else {
            throw ToolError.failed("\(app.localizedName ?? "App") has no window")
        }
        return w
    }

    static func windowAction(app: NSRunningApplication, title: String?, action: String, frame: CGRect?) throws -> String {
        let win = try window(app: app, title: title)
        switch action {
        case "focus":
            app.unhide(); app.activate()
            AXUIElementPerformAction(win, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
        case "minimize":
            AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        case "restore":
            AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        case "close":
            guard let b = AX.element(win, kAXCloseButtonAttribute), AX.press(b) else { throw ToolError.failed("Window has no close button") }
        case "zoom":
            guard let b = AX.element(win, kAXZoomButtonAttribute), AX.press(b) else { throw ToolError.failed("Window has no zoom button") }
        case "fullscreen":
            let current = (AX.attr(win, "AXFullScreen") as? Bool) ?? false
            AXUIElementSetAttributeValue(win, "AXFullScreen" as CFString, (!current) as CFBoolean)
        case "move_resize":
            guard let frame else { throw ToolError.invalid("move_resize needs x, y, width, height") }
            AX.setFrame(win, frame)
        default:
            guard let target = WindowLayout.frame(action, in: visibleFrame(of: win)) else {
                throw ToolError.invalid("Unknown window action '\(action)'")
            }
            AX.setFrame(win, target)
        }
        return "\(action) applied to \(app.localizedName ?? "window")."
    }

    enum Arrangement: String { case left = "tile_left", right = "tile_right", minimized = "minimize", fullScreen, notFullScreen }

    /// For requests done without Claude, who would see if it hadn't worked: this looks itself, and throws so that Claude takes over.
    static func arrange(_ app: NSRunningApplication, _ arrangement: Arrangement) async throws -> String {
        let win = try window(app: app, title: nil), name = app.localizedName ?? "The window"
        var isFullScreen: Bool { AX.attr(win, "AXFullScreen") as? Bool ?? false }
        let isDone: () -> Bool, done: String
        var action = arrangement.rawValue
        switch arrangement {
        case .minimized:
            (isDone, done) = ({ AX.attr(win, kAXMinimizedAttribute) as? Bool == true }, "Minimized \(name).")
        case .fullScreen, .notFullScreen:
            let wanted = arrangement == .fullScreen
            (isDone, done) = ({ isFullScreen == wanted }, wanted ? "\(name) is full screen." : "\(name) is no longer full screen.")
            if isDone() { return done }
            action = "fullscreen"   // switches back and forth
        case .left, .right:
            guard !isFullScreen, let place = WindowLayout.frame(arrangement.rawValue, in: visibleFrame(of: win)) else { throw ToolError.failed("\(name) is full screen, so it can't be put beside another window") }
            isDone = { AX.frame(win).map { WindowLayout.isAt(place, $0) } ?? false }
            done = "\(name) is on the \(arrangement == .left ? "left" : "right")."
        }
        _ = try windowAction(app: app, title: nil, action: action, frame: nil)
        guard await waitUntil(2, isDone) else { throw ToolError.failed("\(name)'s window didn't change as asked (\(action))") }
        return done
    }

    /// Visible frame (minus menu bar and Dock) of the screen holding the window, in global top-left coordinates.
    private static func visibleFrame(of win: AXUIElement) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let f = AX.frame(win) ?? .zero
        let screens = NSScreen.screens.map { (WindowLayout.topLeft($0.frame, primaryHeight: primaryHeight), $0) }
        guard let screen = screens.first(where: { $0.0.contains(CGPoint(x: f.midX, y: f.midY)) })?.1 ?? NSScreen.main ?? NSScreen.screens.first else { return .zero }
        return WindowLayout.topLeft(screen.visibleFrame, primaryHeight: primaryHeight)
    }

    // MARK: System

    /// Mission Control.app takes "1" for Show Desktop and "2" for App Exposé; no args opens Mission Control.
    static func missionControl(_ arg: String?) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/System/Applications/Mission Control.app/Contents/MacOS/Mission Control")
        p.arguments = arg.map { [$0] } ?? []
        try p.run()
    }
}
