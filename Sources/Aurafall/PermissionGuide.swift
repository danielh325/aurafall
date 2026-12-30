import AppKit
import SwiftUI

/// The two permissions macOS lets you grant by dropping an app into a list in System Settings.
enum DropPermission: String, CaseIterable {
    case accessibility = "Accessibility", screen = "Screen Recording"

    @MainActor var granted: Bool { self == .screen ? Permissions.screen : Permissions.accessibility }
    var service: String { self == .screen ? "ScreenCapture" : "Accessibility" }
    /// Asking for access makes macOS list the app, switched off.
    @MainActor func addToList() {
        switch self {
        case .screen: CGRequestScreenCaptureAccess()
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
    }
    var pane: URL { URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(service)")! }
}

/// Puts Aurafall in the System Settings list, then sticks a small bar under that window saying to switch it on.
/// The bar also holds the app to drag in, in case macOS didn't list it.
@MainActor
final class PermissionGuide: ObservableObject {
    static let shared = PermissionGuide()
    nonisolated static let size = CGSize(width: 480, height: 78)
    private static let settingsID = "com.apple.systempreferences"
    private static let openTimeout: TimeInterval = 15

    @Published private(set) var target: DropPermission?
    private var panel: NSPanel?
    private var follow: Task<Void, Never>?
    private var cleared: Set<DropPermission> = []
    private var hidden: [NSWindow] = []

    func start(_ permission: DropPermission) {
        target = permission
        follow?.cancel()
        if hidden.isEmpty {   // nothing of ours may cover the list
            hidden = NSApp.windows.filter { $0.isVisible && $0 !== panel }
            hidden.forEach { $0.orderOut(nil) }
        }
        follow = Task {
            await clearOldEntry(permission)
            guard !Task.isCancelled else { return }
            permission.addToList()
            NSWorkspace.shared.open(permission.pane)
            await stickToSettings()
        }
    }

    func stop() {
        follow?.cancel()
        follow = nil
        target = nil
        panel?.orderOut(nil)
        hidden.forEach { $0.orderFront(nil) }
        hidden = []
    }

    func reopen() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$1\"", "sh", Bundle.main.bundlePath]
        do { try p.run() } catch { NSLog("Aurafall couldn't schedule its reopen: \(error)"); return }
        NSApp.terminate(nil)
    }

    /// After an update macOS keeps an entry for the old build that looks on but does nothing, and blocks a new one.
    /// Only touches Aurafall's own entry, and only once per run so it can't undo a grant just given.
    private func clearOldEntry(_ permission: DropPermission) async {
        guard !permission.granted, let id = Bundle.main.bundleIdentifier, cleared.insert(permission).inserted else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", permission.service, id]
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { NSLog("Aurafall couldn't clear its old permission entry: \(error)"); return }
        await AppControl.waitUntil(3) { !p.isRunning }
    }

    private func stickToSettings() async {
        let started = Date()
        var seen = false
        while !Task.isCancelled, let target {
            if target.granted {
                if let next = DropPermission.allCases.first(where: { !$0.granted }) { start(next) } else { stop() }
                return
            }
            if let window = Self.settingsWindow(), let primary = NSScreen.screens.first {
                seen = true
                let frame = WindowLayout.topLeft(window, primaryHeight: primary.frame.height)   // the flip is its own inverse
                let visible = (NSScreen.screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) } ?? primary).visibleFrame
                place(Self.origin(below: frame, in: visible))
            } else {
                panel?.orderOut(nil)   // on another Space or minimised; come back when it does
                let running = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.settingsID).isEmpty
                // Closing its window quits System Settings.
                if !running, seen || Date().timeIntervalSince(started) > Self.openTimeout { return stop() }
            }
            try? await Task.sleep(for: .milliseconds(60))
        }
    }

    private func place(_ origin: CGPoint) {
        let panel = panel ?? makePanel()
        self.panel = panel
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        let front = NSWorkspace.shared.frontmostApplication
        let relevant = front?.bundleIdentifier == Self.settingsID || front?.processIdentifier == AppControl.ownPID
        if relevant { if !panel.isVisible { panel.orderFrontRegardless() } } else { panel.orderOut(nil) }
    }

    /// Centred just under the window, or over its bottom edge when the screen has no room left below.
    nonisolated static func origin(below window: CGRect, in visible: CGRect) -> CGPoint {
        let x = min(max(window.midX - size.width / 2, visible.minX), visible.maxX - size.width)
        return CGPoint(x: x.rounded(), y: max(window.minY - size.height - 8, visible.minY + 8).rounded())
    }

    private static func settingsWindow() -> CGRect? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: settingsID).first else { return nil }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.filter { $0[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier && $0[kCGWindowLayer as String] as? Int == 0 }
            .compactMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
            .max { $0.width * $0.height < $1.width * $1.height }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: PermissionGuideView(guide: self).inOwnLanguage())
        return p
    }
}

struct PermissionGuideView: View {
    @ObservedObject var guide: PermissionGuide

    private var steps: (title: String, detail: String) {
        switch guide.target {
        case .screen: (tr("Switch on \(AppName.current) in the list above"), tr("Then press Reopen. Not listed? Drag this up into it."))
        case _ where Permissions.perAppControl:
            (tr("Click + above, then choose \(AppName.current)"), tr("Pick Override System Protections, read and OK each item, then Allow. This gives \(AppName.current) full control of your Mac."))
        default: (tr("Switch on \(AppName.current) in the list above"), tr("Not listed? Drag this up into it."))
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            // The whole left side drags, not just the icon.
            DraggableApp()
                .overlay(alignment: .leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(steps.title).font(.system(size: 13, weight: .semibold))
                        Text(steps.detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, DraggableApp.iconSize + 12)
                    .allowsHitTesting(false)
                }
            // macOS only applies Screen Recording to an app when it next opens.
            if guide.target == .screen { Button("Reopen") { guide.reopen() }.buttonStyle(.glassProminent).tint(Brand.ember) }
            Button { guide.stop() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 18) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Close").accessibilityLabel("Close")
        }
        .padding(.horizontal, 14)
        .frame(width: PermissionGuide.size.width, height: PermissionGuide.size.height)
        .glassEffect(.regular.tint(Brand.coral.opacity(0.15)), in: .rect(cornerRadius: 20))
    }
}

/// Drags the app as a real file, exactly like dragging it from Finder.
struct DraggableApp: NSViewRepresentable {
    static let iconSize: CGFloat = 44

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}

    final class DragView: NSView, NSDraggingSource {
        private let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        private var iconRect: CGRect { CGRect(x: 0, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize) }

        override var mouseDownCanMoveWindow: Bool { false }
        override func draw(_ dirtyRect: NSRect) { icon.draw(in: iconRect) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {}   // keep the press so the drag starts here
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDragged(with event: NSEvent) {
            let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
            let at = convert(event.locationInWindow, from: nil)
            item.setDraggingFrame(CGRect(x: at.x - iconSize / 2, y: at.y - iconSize / 2, width: iconSize, height: iconSize), contents: icon)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .link, .generic] : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            NSLog("Aurafall drag ended, accepted=\(!operation.isEmpty)")
        }
    }
}
