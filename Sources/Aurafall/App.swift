import AppKit
import SwiftUI

@main
struct AurafallApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    init() {
        AwayWatchdog.runIfAsked()
        // Build-time hook: scripts/bundle.sh renders the Dock/Finder icon from the logo view.
        if let i = CommandLine.arguments.firstIndex(of: "--export-icon"), i + 1 < CommandLine.arguments.count {
            let url = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            let ok = MainActor.assumeIsolated { AppIcon.writePNG(to: url) }
            exit(ok ? 0 : 1)
        }
    }

    var body: some Scene {
        Settings {
            SettingsView().environmentObject(AppSettings.shared).tint(Brand.coral)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Open \(AppName.current) Bar") { BarController.shared.show() }
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var onboardingWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.applicationIconImage = AppIcon.image()
        do {
            try MCPServer.shared.start()
        } catch {
            Session.shared.reply = "Couldn't start the local tool server: \(error)"
        }
        OverlayController.shared.start()
        Away.shared.recover()

        let control = ComputerControl.shared
        control.startMonitoring()
        control.onDoubleEscape = { if Session.shared.isOpen { Session.shared.stop() } }
        control.onHumanInput = {
            if case .acting = Session.shared.phase { Session.shared.phase = .paused }
        }

        Hotkey.shared.action = { BarController.shared.toggle() }
        Hotkey.shared.tabAction = { Session.shared.resolveConfirm(true) }
        Hotkey.shared.register(AppSettings.shared.shortcut)

        Agent.shared.prewarm()
        if Self.needsSetup { showOnboarding() } else { BarController.shared.show() }
        Speaker.shared.warmUp()
        Task { await Dictation.shared.loadIfDownloaded() }
        if VoiceCheck.shared.isOn { Task { await VoiceCheck.shared.load() } }
        Voice.shared.updateStandby()
        ReactionLog.shared.applySetting()
        if AppSettings.shared.phoneLink { PhoneLink.shared.applySetting() }
    }

    /// The access page opens on every launch until Screen Recording and Accessibility are granted.
    private static var needsSetup: Bool {
        !AppSettings.shared.onboarded || !Permissions.screen || !(Permissions.accessibility || Permissions.someAppsOnly)
    }

    /// Clicking the Dock icon opens the bar.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Launch via `open` can also send reopen; keep the bar hidden until onboarding is done.
        if let window = onboardingWindow, window.isVisible { window.makeKeyAndOrderFront(nil) } else { BarController.shared.show() }
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Open \(AppName.current) Bar", action: #selector(openBar), keyEquivalent: "")
        menu.addItem(withTitle: "Stop", action: #selector(stopSession), keyEquivalent: "")
        menu.addItem(withTitle: "Leave it running", action: #selector(toggleAway), keyEquivalent: "").state = Away.shared.isOn ? .on : .off
        return menu
    }

    @objc private func openBar() { BarController.shared.show() }
    @objc private func stopSession() { Session.shared.stop() }

    /// The bar then says what happens next, or why it couldn't.
    @objc private func toggleAway() {
        if Away.shared.isOn { return Away.shared.end() }
        do { try Away.shared.start() } catch { Session.shared.reply = (error as? ToolError)?.message ?? error.localizedDescription }
        BarController.shared.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Agent.shared.interrupt()
        AgentJobs.shared.cancelAll()
    }

    private func showOnboarding() {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: OnboardingView {
            self.onboardingWindow?.close()
            BarController.shared.show()
        }.environmentObject(AppSettings.shared))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        onboardingWindow = window
    }
}
