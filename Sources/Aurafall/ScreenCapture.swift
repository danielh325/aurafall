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
    ]
    static func matches(_ bundleID: String?) -> Bool { bundleID.map { ids.contains($0.lowercased()) } ?? false }
}

struct Screenshot {
    let jpegBase64: String
    let hidPasswords: Bool
    let mapping: ScreenMapping
}

@MainActor
final class ScreenCapture {
    static let shared = ScreenCapture()
    static let maxWidth: CGFloat = 1024, phoneWidth: CGFloat = 1600   // ~35% fewer image tokens than 1280; UI text stays readable

    /// Mapping of the most recent capture; tool coordinates are interpreted against it.
    private(set) var mapping: ScreenMapping?

    /// A picture for the phone is sharper, and must not change what Claude's coordinates mean.
    func capture(forPhone: Bool = false, quality: Double = 0.7) async throws -> Screenshot {
        guard CGPreflightScreenCaptureAccess() else {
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
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: quality]) else {
            throw ToolError.failed("Could not encode screenshot")
        }
        let map = ScreenMapping(displayBounds: bounds, imageSize: CGSize(width: image.width, height: image.height))
        if !forPhone { mapping = map }
        return Screenshot(jpegBase64: data.base64EncodedString(), hidPasswords: hidPasswords, mapping: map)
    }

    // Querying shareable content costs tens of ms per screenshot; displays and our own app rarely change.
    private var cachedContent: (content: SCShareableContent, at: Date)?
    private static let contentTTL: TimeInterval = 5

    private func shareableContent() async throws -> SCShareableContent {
        // A password window that opened since the last look must not slip through the cache.
        let passwordsRunning = NSWorkspace.shared.runningApplications.contains { PasswordApps.matches($0.bundleIdentifier) }
        // Closing the lid can swap one display for another.
        if !passwordsRunning, let cached = cachedContent, Date().timeIntervalSince(cached.at) < Self.contentTTL,
           cached.content.displays.allSatisfy({ CGDisplayIsOnline($0.displayID) != 0 }) { return cached.content }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        cachedContent = (content, Date())
        return content
    }

    /// Converts model coordinates to global points, capturing first if we have no mapping yet.
    func point(x: Double, y: Double) async throws -> CGPoint {
        if mapping == nil { _ = try await capture() }
        guard let mapping else { throw ToolError.failed("No screen mapping") }
        return mapping.toScreen(x: x, y: y)
    }
}
