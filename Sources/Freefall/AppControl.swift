import AppKit
import ApplicationServices

/// How an open_app target should be resolved.
enum AppTarget: Equatable {
    case path(String), bundleID(String), name(String)

    static func classify(_ raw: String) -> AppTarget {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("/") || s.hasPrefix("~") { return .path((s as NSString).expandingTildeInPath) }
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
        if let exact = apps.first(where: { $0.localizedName?.lowercased() == q || $0.bundleIdentifier?.lowercased() == q }) { return exact }
        if let partial = apps.first(where: { $0.localizedName?.lowercased().contains(q) == true }) { return partial }
        throw ToolError.invalid("'\(query)' is not running. Use list_apps to see running apps.")
    }

    static func quit(_ query: String, force: Bool) throws -> String {
        let app = try find(query)
        let name = app.localizedName ?? query
        let ok = force ? app.forceTerminate() : app.terminate()
        guard ok else { throw ToolError.failed("\(name) refused to quit") }
        return force ? "Force-quit \(name)." : "Asked \(name) to quit (it may show a save dialog)."
    }

    static func open(_ target: String) async throws {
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
        case .bundleID(let id):
            guard let url = ws.urlForApplication(withBundleIdentifier: id) else { throw ToolError.invalid("No app with bundle id \(id)") }
            app = try await ws.openApplication(at: url, configuration: config)
        case .name(let name):
            if let running = try? find(name) {
                running.unhide(); running.activate()
                app = running
            } else {
                app = try await ws.openApplication(at: try locate(name), configuration: config)
            }
        }
        let launched = !before.contains(app.processIdentifier)
        let ready = await waitUntil(launched ? 2 : 0.6) { isFront(app) && hasWindow(app) }
        if launched, ready { try? await Task.sleep(for: .milliseconds(200)) }   // a brand-new window needs a beat to take keys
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
                                     "/System/Library/CoreServices", NSHomeDirectory() + "/Applications"]

    /// The installed or running app a person clearly means by this name, or nil.
    static func installedName(_ name: String) -> String? {
        let onDisk = appFolders.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
            .filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
        return bestName(name, among: regularApps().compactMap(\.localizedName) + onDisk)
    }

    /// The exact name, else the only one ending in that word ("chrome" → "Google Chrome").
    static func bestName(_ name: String, among names: [String]) -> String? {
        let q = name.lowercased()
        if let exact = names.first(where: { $0.lowercased() == q }) { return exact }
        let endings = Set(names.filter { $0.lowercased().hasSuffix(" " + q) })
        return endings.count == 1 ? endings.first : nil
    }

    private static func locate(_ name: String) throws -> URL {
        let dirs = appFolders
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

    /// Visible frame (minus menu bar and Dock) of the screen holding the window, in global top-left coordinates.
    private static func visibleFrame(of win: AXUIElement) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let f = AX.frame(win) ?? .zero
        let screens = NSScreen.screens.map { (WindowLayout.topLeft($0.frame, primaryHeight: primaryHeight), $0) }
        let screen = screens.first { $0.0.contains(CGPoint(x: f.midX, y: f.midY)) }?.1 ?? NSScreen.main ?? NSScreen.screens[0]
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
