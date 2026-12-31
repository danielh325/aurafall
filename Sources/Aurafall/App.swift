import AppKit
import CoreML
import SwiftUI

@main
struct AurafallApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    init() {
        if CommandLine.arguments.dropFirst().first == "--check-bundle" {
            do {
                try MainActor.assumeIsolated { try Self.checkBundle() }
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("Bundle check failed: \(error)\n".utf8))
                exit(1)
            }
        }
        AwayWatchdog.runIfAsked()
        MainActor.assumeIsolated { ChatWatch.checkIfAsked(); ChatScanCheck.checkIfAsked(); ConditionCheck.checkIfAsked() }
        // Build-time hook: scripts/bundle.sh renders the Dock/Finder icon from the logo view.
        if let i = CommandLine.arguments.firstIndex(of: "--export-icon"), i + 1 < CommandLine.arguments.count {
            let url = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            let ok = MainActor.assumeIsolated { AppIcon.writePNG(to: url) }
            exit(ok ? 0 : 1)
        }
        // For looking at the settings in both languages without opening the app: `--draw-settings <folder>`.
        if let i = CommandLine.arguments.firstIndex(of: "--draw-settings"), i + 1 < CommandLine.arguments.count {
            MainActor.assumeIsolated { Interface.drawSettings(to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) }
            exit(0)
        }
        signal(SIGPIPE, SIG_IGN)   // or a request sent to a Claude that has just stopped would end the app without a word; the programs it starts don't inherit this
    }

    /// Exercise the shipped resources before starting input monitors, accounts or network services.
    @MainActor private static func checkBundle() throws {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        for name in ["VoiceCheck", "SpeechDetector", "VoiceFilter", "VoiceFilterKey"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else {
                throw ToolError.failed("Missing bundled model \(name)")
            }
            _ = try MLModel(contentsOf: url, configuration: config)
        }
        for path in ["Phone/index.html", "Phone/app.js", "Phone/link.js", "Phone/recorder.js", "Phone/sound.js", "Logo.png"] {
            guard let url = Bundle.main.resourceURL?.appendingPathComponent(path), try !Data(contentsOf: url).isEmpty else {
                throw ToolError.failed("Missing resource \(path)")
            }
        }
        guard Interface.translate("Quiet hours", .zh) == "安静时段", Interface.translate("Quiet hours", .en) == "Quiet hours" else { throw ToolError.failed("Missing Chinese texts") }
        let tools = Tools.definitions.compactMap { $0["name"] as? String }
        let required = ["do_steps", "ui_tree", "browser_read", "start_agents", "agent_results", "confirm_action", "annotate"]
        guard tools.count == Set(tools).count, required.allSatisfy(tools.contains),
              JSONSerialization.isValidJSONObject(Tools.definitions),
              QuickRoute.chain(HeardNames.correct("Open nodes and scroll down two pages"), appNamed: { $0 == "Notes" ? $0 : nil })
                == [.openApp("Notes"), .scroll(2 * ComputerControl.pageScroll)],
              LiveGuide.question("/live check") == "check" else {
            throw ToolError.failed("Tool registration or local routing failed")
        }
        print("Bundle OK. \(tools.count) tools, local command chain, live command, phone assets, four Core ML models and the Chinese texts.")
    }

    var body: some Scene {
        Settings {
            SettingsView().environmentObject(AppSettings.shared)
                .background(SettingsWindowStyle())
        }
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 880, height: 674)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Open \(AppName.current) Bar") { BarController.shared.show() }
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var onboardingWindow: SetupWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.applicationIconImage = AppIcon.image()
        AX.limitWaiting()
        do {
            try MCPServer.shared.start()
        } catch {
            Session.shared.reply = "Couldn't start the local tool server: \(error)"
        }
        OverlayController.shared.start()
        Away.shared.recover()
        TaskScheduler.shared.start()

        let control = ComputerControl.shared
        control.startMonitoring()
        control.onDoubleEscape = { if Session.shared.isOpen { Session.shared.stop() } }
        control.onHumanInput = {
            if case .acting = Session.shared.phase { Session.shared.phase = .paused }
        }

        Hotkey.shared.action = { BarController.shared.toggle() }
        Hotkey.shared.tabAction = { Session.shared.resolveConfirm(true) }
        // Whoever starts with the app gets one that works. Later it stays as they know it.
        if !AppSettings.shared.onboarded, AppSettings.shared.shortcut.isTaken, let free = ShortcutPreset.free { AppSettings.shared.shortcutRaw = free.rawValue }
        Hotkey.shared.register(AppSettings.shared.shortcut)

        AppSettings.shared.expectChoiceOfAI()
        Language.standard = AppSettings.shared.ownLanguage
        TeachMerge.shared.tidy()
        SavedRoutines.shared.tidy()
        TimingLog.shared.tidy()
        AppSettings.shared.splitConfirmations()
        Agent.shared.prewarm()
        if Self.needsSetup { showOnboarding() } else { showBarOrChoice() }
        Speaker.shared.warmUp()
        Task { await Dictation.shared.loadIfDownloaded() }
        if VoiceCheck.shared.isOn { Task { await VoiceCheck.shared.load() } }
        Voice.shared.updateStandby()
        ReactionLog.shared.applySetting()
        ChatScan.shared.applySetting()
        UsageAlerts.shared.applySetting()
        ChineseSpeech.shared.applySetting()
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
        menu.addItem(withTitle: tr("Open \(AppName.current) Bar"), action: #selector(openBar), keyEquivalent: "")
        menu.addItem(withTitle: tr("Stop"), action: #selector(stopSession), keyEquivalent: "")
        let left = Away.shared.timeLeft.map { tr(" (\(AwakeTime.short($0)) left)") } ?? ""
        menu.addItem(withTitle: tr("Stay awake") + left, action: #selector(toggleAway), keyEquivalent: "").state = Away.shared.isOn ? .on : .off
        return menu
    }

    @objc private func openBar() { BarController.shared.show() }
    @objc private func stopSession() { Session.shared.stop() }

    /// The bar then says what happens next, or why it couldn't.
    @objc private func toggleAway() {
        if Away.shared.isOn { return Away.shared.end() }
        do { try Away.shared.start(.chosen) } catch { Session.shared.reply = (error as? ToolError)?.message ?? error.localizedDescription }
        BarController.shared.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        SavedRoutines.shared.keep()
        Agent.shared.interrupt()
        AgentJobs.shared.cancelAll()
    }

    private func showBarOrChoice() {
        if AppSettings.shared.mustChooseAI { AIChoice.shared.show() } else { BarController.shared.show() }
    }

    private func showOnboarding() {
        onboardingWindow = SetupWindow(OnboardingView {
            self.onboardingWindow?.close()
            self.showBarOrChoice()
        })
        onboardingWindow?.show()
    }
}
