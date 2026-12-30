import AppKit
import ScreenCaptureKit

/// Maps between screenshot pixel space (what the model sees) and global screen points.
struct ScreenMapping: Equatable {
    var displayBounds: CGRect      // global CG coordinates, top-left origin, in points
    var imageSize: CGSize          // pixels of the image sent to the model

    func toScreen(x: Double, y: Double) -> CGPoint {
        CGPoint(x: displayBounds.minX + x * displayBounds.width / imageSize.width,
                y: displayBounds.minY + y * displayBounds.height / imageSize.height)
    }

    func toImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - displayBounds.minX) * imageSize.width / displayBounds.width,
                y: (p.y - displayBounds.minY) * imageSize.height / displayBounds.height)
    }
}

/// Apps whose windows are never captured or read.
enum PasswordApps {
    private static let ids: Set<String> = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "org.keepassxc.keepassxc",
        "com.dashlane.dashlanephonefinal", "com.dashlane.dashlane", "com.lastpass.lastpass", "me.proton.pass.electron",
        "com.apple.keychainaccess", "com.apple.passwords", "com.apple.securityagent",
        "com.nordsec.nordpass", "com.keepersecurity.passwordmanager", "in.sinew.enpass-desktop", "com.markmcguill.strongbox",
        "com.hicknhacksoftware.macpass", "net.antelle.keeweb", "com.sibersystems.roboform", "com.sibersystems.roboformmac",
        "com.nordpass.safari.app.password.manager", "com.callpod.keepermac.lite", "com.lastpass.lastpassforsafari",   // from the App Store
    ]
    /// Their helpers too, such as the window that Apple Passwords opens from the menu bar.
    static func matches(_ bundleID: String?) -> Bool {
        var id = bundleID?.lowercased() ?? ""
        while !ids.contains(id) {
            guard let dot = id.lastIndex(of: ".") else { return false }
            id = String(id[..<dot])
        }
        return true
    }

    /// Those with a window on the screen. The others can't be in a picture, and macOS doesn't list them for one, so they are no reason to refuse it.
    static func onScreen() -> Set<pid_t> {
        let running = Set(NSWorkspace.shared.runningApplications.filter { matches($0.bundleIdentifier) }.map(\.processIdentifier))
        guard !running.isEmpty else { return [] }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        return onScreen(running, owners: windows?.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t })
    }
    /// All of them if macOS doesn't say whose windows are on the screen.
    static func onScreen(_ running: Set<pid_t>, owners: [pid_t]?) -> Set<pid_t> { owners.map { running.intersection($0) } ?? running }
}

/// The result of a call into macOS, or an error if it takes too long. Some never come back, and they can't be cancelled.
func within<T>(_ limit: Duration, else problem: String, _ work: @escaping () async throws -> T) async throws -> T {
    let first = AsyncThrowingStream<T, Error> { out in
        let late = Task { try await Task.sleep(for: limit); out.finish(throwing: ToolError.failed(problem)) }
        out.onTermination = { _ in late.cancel() }
        Task { do { out.yield(try await work()); out.finish() } catch { out.finish(throwing: error) } }
    }
    for try await result in first { return result }
    throw CancellationError()
}

struct Screenshot {
    let jpeg: Data
    var jpegBase64: String { jpeg.base64EncodedString() }
    let hidPasswords: Bool
    let mapping: ScreenMapping
}

@MainActor
final class ScreenCapture {
    static let shared = ScreenCapture()
    static let maxWidth: CGFloat = 1024, phoneWidth: CGFloat = 1600   // ~35% fewer image tokens than 1280; UI text stays readable

    /// Mapping of the most recent capture; tool coordinates are interpreted against it.
    private(set) var mapping: ScreenMapping?

    private var live: LiveFrames?
    private var encoded: (revision: UInt64, quality: Double, jpeg: Data)?
    private var after = 0.0
    private var epoch = 0
    private var expiry: Task<Void, Never>?
    private var mappedDisplay: CGDirectDisplayID?
    var streaming = false {
        didSet { if !streaming { stopStream() } }
    }
    func actionFinished() { after = LiveFrames.now }
    func stopStream() {
        expiry?.cancel()
        expiry = nil
        epoch &+= 1
        live?.stop()
        live = nil
        encoded = nil
    }

    /// A picture for the phone is sharper, and must not change what Claude's coordinates mean.
    func capture(forPhone: Bool = false, quality: Double = 0.7, updateMapping: Bool = true) async throws -> Screenshot {
        let end = Performance.span("Capture")
        defer { end() }
        let started = epoch
        guard CGPreflightScreenCaptureAccess() else {
            stopStream()
            throw ToolError.permission("Screen Recording permission is not granted. Ask the user to enable it in System Settings › Privacy & Security › Screen Recording.")
        }
        let content = try await shareableContent()
        let mouse = CGEvent(source: nil)?.location ?? .zero
        let displays = content.displays.filter { AwayCalls.isReal($0.displayID) }
        guard let display = displays.first(where: { CGDisplayBounds($0.displayID).contains(mouse) }) ?? displays.first ?? content.displays.first else {
            throw ToolError.failed("No display found")
        }
        // Hide our own bar/overlay so the model sees the user's real screen.
        let mine = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let passwords = content.applications.filter { PasswordApps.matches($0.bundleIdentifier) }
        let hidPasswords = content.windows.contains { w in w.isOnScreen && w.windowLayer == 0 && passwords.contains { $0.processID == w.owningApplication?.processID } }
        let filter = SCContentFilter(display: display, excludingApplications: mine + passwords, exceptingWindows: [])
        let bounds = CGDisplayBounds(display.displayID)
        let scale = min(1, (forPhone ? Self.phoneWidth : Self.maxWidth) / bounds.width)
        let config = SCStreamConfiguration()
        config.width = Int(bounds.width * scale)
        config.height = Int(bounds.height * scale)
        config.showsCursor = true
        let excluded = Set(passwords.map(\.processID))
        guard PasswordApps.onScreen().isSubset(of: excluded) else {
            cachedContent = nil
            stopStream()
            throw ToolError.failed("Protected apps changed. Take a new screenshot.")
        }
        let key = LiveFrames.Key(display: display.displayID, bounds: bounds, width: config.width, height: config.height, apps: Set(content.applications.map(\.processID)))
        var bytes: Data?
        if !forPhone, streaming, started == epoch, AppSettings.shared.liveFrames, excluded.isEmpty {
            if live?.key != key {
                stopStream()
                // Only applications present at filter creation may ever enter the stream.
                let allowed = content.applications.filter { $0.processID != ProcessInfo.processInfo.processIdentifier && !PasswordApps.matches($0.bundleIdentifier) }
                live = try? LiveFrames(key: key, filter: SCContentFilter(display: display, including: allowed, exceptingWindows: []))
            }
            expiry?.cancel()
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                self?.stopStream()
            }
            if let source = live, let frame = source.latest(after: after) {
                if let encoded, encoded.revision == frame.revision, encoded.quality == quality { bytes = encoded.jpeg }
                else {
                    bytes = try? await Task.detached(priority: .userInitiated) { try ScreenJPEG.encode(frame, quality: quality) }.value
                    if let bytes, live === source { encoded = (frame.revision, quality, bytes) }
                }
                if live !== source || frame.at < after { bytes = nil }
                else if bytes != nil { Performance.trace.emitEvent("LiveFrame") }
            }
        } else if !excluded.isEmpty || !AppSettings.shared.liveFrames { stopStream() }
        if bytes == nil {
            let image = try await Self.picture(filter, config)
            bytes = try await Task.detached(priority: .userInitiated) { try ScreenJPEG.encode(image, quality: quality) }.value
        }
        try Task.checkCancellation()
        guard let bytes, PasswordApps.onScreen().isSubset(of: excluded), CGDisplayIsOnline(key.display) != 0, CGDisplayBounds(key.display) == bounds else {
            stopStream()
            throw ToolError.failed("The display or protected apps changed. Take a new screenshot.")
        }
        let map = ScreenMapping(displayBounds: bounds, imageSize: CGSize(width: key.width, height: key.height))
        if !forPhone, updateMapping { mapping = map; mappedDisplay = key.display }
        return Screenshot(jpeg: bytes, hidPasswords: hidPasswords, mapping: map)
    }

    /// A sharp picture of only this app's front window, for Aurafall to read on this Mac: it isn't kept, and neither Claude nor anyone else gets it.
    func frontWindow(of app: NSRunningApplication) async throws -> (image: CGImage, area: CGRect)? {
        guard CGPreflightScreenCaptureAccess(), !PasswordApps.matches(app.bundleIdentifier) else { return nil }
        let content = try await shareableContent()
        guard let front = AppControl.frontFrame(of: app.processIdentifier), let display = content.displays.first(where: { CGDisplayBounds($0.displayID).contains(front.center) }) else { return nil }
        guard let shown = content.applications.first(where: { $0.processID == app.processIdentifier }) else {
            cachedContent = nil   // it opened its first window since
            return nil
        }
        let bounds = CGDisplayBounds(display.displayID), area = front.intersection(bounds)
        let filter = SCContentFilter(display: display, including: [shown], exceptingWindows: []), sharpness = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.sourceRect = area.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        config.width = Int(area.width * sharpness)
        config.height = Int(area.height * sharpness)
        config.showsCursor = false
        return (try await Self.picture(filter, config), area)
    }

    private static let patience = Duration.seconds(8), noPicture = "macOS gave out no picture of the screen in time. Try once more; if that fails too, go on without one."
    static func picture(_ filter: SCContentFilter, _ config: SCStreamConfiguration) async throws -> CGImage {
        try await within(patience, else: noPicture) { try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) }
    }
    /// The displays, apps and windows there are to take a picture of.
    static func listing(desktop: Bool = true, hidden: Bool = false) async throws -> SCShareableContent {
        try await within(patience, else: noPicture) { try await SCShareableContent.excludingDesktopWindows(!desktop, onScreenWindowsOnly: !hidden) }
    }

    // Querying shareable content costs tens of ms per screenshot; displays and our own app rarely change.
    private var cachedContent: (content: SCShareableContent, at: Date, running: Set<pid_t>)?
    private static let contentTTL: TimeInterval = 5

    private func shareableContent() async throws -> SCShareableContent {
        let running = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
        // Closing the lid can swap one display for another.
        var onlineCount: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &onlineCount)
        var onlineIDs = [CGDirectDisplayID](repeating: 0, count: Int(onlineCount))
        if onlineCount > 0 { CGGetOnlineDisplayList(onlineCount, &onlineIDs, &onlineCount) }
        if let cached = cachedContent, cached.running == running, Date().timeIntervalSince(cached.at) < Self.contentTTL,
           PasswordApps.onScreen().isSubset(of: cached.content.applications.map(\.processID)),   // one that opened a window since the last look must not slip through the cache
           Set(onlineIDs.prefix(Int(onlineCount))) == Set(cached.content.displays.map(\.displayID)) { return cached.content }
        let content = try await Self.listing()
        cachedContent = (content, Date(), running)
        return content
    }

    /// The same if the picture is still about this display; nil otherwise.
    func pointNow(x: Double, y: Double) -> CGPoint? {
        guard let mapping, let mappedDisplay, CGDisplayBounds(mappedDisplay) == mapping.displayBounds else { return nil }
        return mapping.toScreen(x: x, y: y)
    }

    /// Converts model coordinates to global points, capturing first if we have no mapping yet.
    func point(x: Double, y: Double) async throws -> CGPoint {
        if mapping == nil { _ = try await capture() }
        guard let mapping, let mappedDisplay, CGDisplayIsOnline(mappedDisplay) != 0, CGDisplayBounds(mappedDisplay) == mapping.displayBounds else {
            throw ToolError.failed("Display changed. Take a fresh screenshot before acting.")
        }
        return mapping.toScreen(x: x, y: y)
    }
}
