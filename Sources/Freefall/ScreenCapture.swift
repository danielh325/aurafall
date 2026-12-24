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

struct Screenshot {
    let jpegBase64: String
    let mapping: ScreenMapping
}

@MainActor
final class ScreenCapture {
    static let shared = ScreenCapture()
    static let maxWidth: CGFloat = 1024   // ~35% fewer image tokens than 1280; UI text stays readable

    /// Mapping of the most recent capture; tool coordinates are interpreted against it.
    private(set) var mapping: ScreenMapping?

    func capture() async throws -> Screenshot {
        guard CGPreflightScreenCaptureAccess() else {
            throw ToolError.permission("Screen Recording permission is not granted. Ask the user to enable it in System Settings › Privacy & Security › Screen Recording.")
        }
        let content = try await shareableContent()
        let mouse = CGEvent(source: nil)?.location ?? .zero
        guard let display = content.displays.first(where: { CGDisplayBounds($0.displayID).contains(mouse) }) ?? content.displays.first else {
            throw ToolError.failed("No display found")
        }
        // Hide our own bar/overlay so the model sees the user's real screen.
        let mine = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
        let bounds = CGDisplayBounds(display.displayID)
        let scale = min(1, Self.maxWidth / bounds.width)
        let config = SCStreamConfiguration()
        config.width = Int(bounds.width * scale)
        config.height = Int(bounds.height * scale)
        config.showsCursor = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) else {
            throw ToolError.failed("Could not encode screenshot")
        }
        let map = ScreenMapping(displayBounds: bounds, imageSize: CGSize(width: image.width, height: image.height))
        mapping = map
        return Screenshot(jpegBase64: data.base64EncodedString(), mapping: map)
    }

    // Querying shareable content costs tens of ms per screenshot; displays and our own app rarely change.
    private var cachedContent: (content: SCShareableContent, at: Date)?
    private static let contentTTL: TimeInterval = 5

    private func shareableContent() async throws -> SCShareableContent {
        if let cached = cachedContent, Date().timeIntervalSince(cached.at) < Self.contentTTL { return cached.content }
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
