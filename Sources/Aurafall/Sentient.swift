import AppKit

/// Hands a task to Sentient OS the way a person does: tap right ⌘ to open Sidekick, type, press Return.
/// It has no URL scheme or API for other apps.
@MainActor
enum Sentient {
    nonisolated static let appName = "Sentient OS"
    static let bundleID = "jesai.Sentient-OS-macOS"
    /// Sidekick's open panel is far bigger than the idle notch (about 185×34).
    private static let openPanelSize = CGSize(width: 300, height: 100)

    nonisolated static func confirmation(_ task: String, _ language: Language) -> String { (language == .zh ? "请 Sentient 做：" : "ask Sentient: ") + task.prefix(120) }

    static func ask(_ task: String) async throws {
        guard Permissions.accessibility else {
            throw ToolError.permission("\(AppName.current) needs Accessibility access to type into Sentient. Turn it on in System Settings › Privacy & Security › Accessibility.")
        }
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil else { throw ToolError.failed("Sentient OS isn't installed.") }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            try await AppControl.open(bundleID)
            throw ToolError.failed("Sentient OS wasn't running, so I started it. Try again in a moment.")
        }
        let control = ComputerControl.shared
        if !panelIsOpen(app) {
            control.tapRightCommand()
            // Never type unless Sidekick is really there: the text would land in whatever app is in front.
            guard await AppControl.waitUntil(1.5, { panelIsOpen(app) }) else {
                throw ToolError.failed("Sentient's Sidekick didn't open. \(AppName.current) taps right ⌘; if you changed that key in Sentient (Settings › Notch & Shortcuts), set it back.")
            }
        }
        try? await Task.sleep(for: .milliseconds(200))   // let the text box take focus
        await control.type(task.split(whereSeparator: \.isNewline).joined(separator: " "))
        try? await Task.sleep(for: .milliseconds(100))
        guard panelIsOpen(app) else { throw ToolError.failed("Sentient's Sidekick closed before the task was sent.") }
        try control.press("return")
    }

    private static func panelIsOpen(_ app: NSRunningApplication) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { w in
            guard w[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier, (w[kCGWindowLayer as String] as? Int ?? 0) > 0,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary, let b = CGRect(dictionaryRepresentation: dict) else { return false }
            return b.width >= openPanelSize.width && b.height >= openPanelSize.height
        }
    }
}
