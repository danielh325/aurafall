import AppKit
import ScreenCaptureKit

/// Where a live view gets its pictures. Only the newest is kept: an old picture of a screen is worth nothing.
protocol VideoSource: AnyObject, Sendable {
    /// `onNew` is called on any thread whenever `newest` has changed.
    func start(_ onNew: @escaping @Sendable () -> Void) async throws
    func stop() async
    /// Looks after itself once a second: another display, other apps. Throws if there is nothing to see any more.
    func check() async throws
    var newest: VideoPicture? { get }
}

struct VideoPicture: @unchecked Sendable {
    let number: Int
    let pixels: CVPixelBuffer
    let changed: Double   // how much of it, from 0 to 1
    let taken: ContinuousClock.Instant
    /// When much of the screen last changed, in this picture or in one before it that nobody got.
    let moved: ContinuousClock.Instant?
    var size: (width: Int, height: Int) { (CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels)) }
}

final class NewestPicture: @unchecked Sendable {
    private let lock = NSLock()
    private var picture: VideoPicture?, count = 0, moved: ContinuousClock.Instant?
    private static let much = 0.02
    var value: VideoPicture? { lock.withLock { picture } }
    func put(_ pixels: CVPixelBuffer, changed: Double) {
        lock.withLock {
            let now = ContinuousClock.now
            count += 1
            if changed >= Self.much { moved = now }
            picture = VideoPicture(number: count, pixels: pixels, changed: changed, taken: now, moved: moved)
        }
    }
    func forget() { lock.withLock { picture = nil } }
}

/// The display with the mouse, while something on it changes, without password apps and Aurafall's own windows: the same as `ScreenCapture` shows a phone.
@MainActor
final class ScreenSource: VideoSource {
    private struct Scene: Equatable { let display: CGDirectDisplayID, bounds: CGRect, apps: Set<pid_t> }
    private nonisolated let kept = NewestPicture()
    private var scene: Scene?, stream: SCStream?, output: Output?, onNew: (@Sendable () -> Void)?
    nonisolated var newest: VideoPicture? { kept.value }

    func start(_ onNew: @escaping @Sendable () -> Void) async throws {
        self.onNew = onNew
        try await check()
    }

    func stop() async {
        let old = stream
        (stream, output, scene, onNew) = (nil, nil, nil, nil)
        try? await old?.stopCapture()
        kept.forget()
    }

    func check() async throws {
        guard CGPreflightScreenCaptureAccess() else { throw ToolError.permission("Screen Recording") }
        guard let onNew else { return }
        let running = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        if let scene, scene.apps == running, output?.hasEnded != true, let now = Self.display(), scene.display == now, scene.bounds == CGDisplayBounds(now) { return }
        let content = try await ScreenCapture.listing(hidden: true)
        guard let id = Self.display(), let display = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first, self.onNew != nil else { throw ToolError.failed("No display found") }
        // Only apps that are known now may ever be seen. A password app that opens later stays hidden, and any other one appears within a second.
        let allowed = content.applications.filter { $0.processID != ProcessInfo.processInfo.processIdentifier && !PasswordApps.matches($0.bundleIdentifier) }
        let filter = SCContentFilter(display: display, including: allowed, exceptingWindows: []), new = Scene(display: display.displayID, bounds: CGDisplayBounds(display.displayID), apps: running)
        if let stream, output?.hasEnded != true, let old = scene, old.display == new.display, old.bounds == new.bounds {
            try await stream.updateContentFilter(filter)
        } else {
            try? await stream?.stopCapture()
            let scale = min(1, ScreenCapture.phoneWidth / new.bounds.width), settings = SCStreamConfiguration()
            (settings.width, settings.height) = (Int(new.bounds.width * scale) & ~1, Int(new.bounds.height * scale) & ~1)
            settings.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            settings.minimumFrameInterval = CMTime(value: 1, timescale: 20)
            settings.queueDepth = 5
            settings.showsCursor = true
            let output = Output(kept, onNew), stream = SCStream(filter: filter, configuration: settings, delegate: output)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "aurafall.video", qos: .userInitiated))
            try await stream.startCapture()
            guard self.onNew != nil else { try? await stream.stopCapture(); return }   // the phone has hung up meanwhile
            (self.stream, self.output) = (stream, output)
        }
        scene = new
    }

    private static func display() -> CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        let real = ids.prefix(Int(count)).filter(AwayCalls.isReal), mouse = CGEvent(source: nil)?.location ?? .zero
        return real.first { CGDisplayBounds($0).contains(mouse) } ?? real.first ?? ids.prefix(Int(count)).first
    }

    private final class Output: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
        private let kept: NewestPicture, onNew: @Sendable () -> Void, lock = NSLock()
        private var ended = false
        var hasEnded: Bool { lock.withLock { ended } }
        init(_ kept: NewestPicture, _ onNew: @escaping @Sendable () -> Void) { (self.kept, self.onNew) = (kept, onNew) }

        func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
            let about = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
            guard type == .screen, about?[.status] as? Int == SCFrameStatus.complete.rawValue, let pixels = buffer.imageBuffer else { return }
            let parts = (about?[.dirtyRects] as? [CFDictionary])?.compactMap { CGRect(dictionaryRepresentation: $0) } ?? []
            let changed = parts.reduce(0) { $0 + $1.width * $1.height } / Double(CVPixelBufferGetWidth(pixels) * CVPixelBufferGetHeight(pixels))
            kept.put(pixels, changed: parts.isEmpty ? 1 : changed)
            onNew()
        }

        func stream(_ stream: SCStream, didStopWithError error: Error) {
            NSLog("Aurafall phone: the live picture stopped: \(error)")
            lock.withLock { ended = true }
            // Ended in macOS's own menu, so it mustn't start again by itself.
            if (error as? SCStreamError)?.code == .userStopped { Task { @MainActor in ScreenWatch.shared.end() } }
        }
    }
}
