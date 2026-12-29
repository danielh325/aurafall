import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Aurafall

/// It looks every second whether something has changed, so nothing of it may stay behind.
@MainActor @Test func theSetupGoesAwayWithItsWindow() async {
    let window = SetupWindow(Text("Setup"))
    weak var shown = window.contentView
    #expect(shown != nil)
    window.close()
    #expect(await AppControl.waitUntil(5) { shown == nil })
}

@Test func aShortcutThatMacOSUsesItselfIsTaken() {
    func key(_ code: Int, _ modifiers: Int, isOn: Bool = true) -> [String: Any] {
        [kHISymbolicHotKeyCode: code, kHISymbolicHotKeyModifiers: modifiers, kHISymbolicHotKeyEnabled: isOn]
    }
    let keys = [key(kVK_Space, controlKey), key(kVK_Space, cmdKey | shiftKey, isOn: false), key(kVK_ANSI_A, optionKey)]
    func taken(_ keyboards: Int) -> [ShortcutPreset] { ShortcutPreset.allCases.filter { $0.isTaken(by: keys, keyboards: keyboards) } }
    #expect(taken(2) == [.controlSpace])
    #expect(taken(1).isEmpty)   // with one keyboard there is none to switch to
}

@MainActor @Test func anAIIsReadyOnlyWithWhatItNeeds() {
    let deepseek = Service(address: "https://api.deepseek.com/anthropic", model: "deepseek-flash"), local = Service(address: "http://localhost:11434", model: "m")
    func ready(_ p: Provider, engine: Bool = true, signedIn: Bool? = nil, _ service: Service? = nil, key: Bool = false) -> Bool {
        AIChoice.isReady(p, hasEngine: engine, isSignedIn: signedIn, service: service, hasKey: key)
    }
    #expect(ready(.claude, signedIn: true) && !ready(.claude, signedIn: false) && !ready(.claude))
    #expect(ready(.deepseek, signedIn: false, deepseek, key: true))   // no Claude account
    #expect(!ready(.deepseek, signedIn: true, deepseek))
    #expect(ready(.other, local) && !ready(.other))
    #expect(!ready(.deepseek, engine: false, deepseek, key: true) && !ready(.claude, engine: false, signedIn: true))
}

@Test func theSignInIsReadFromClaudeCode() {
    #expect(Engine.isSignedIn(Data(#"{"loggedIn": true, "authMethod": "claude.ai"}"#.utf8)) == true)
    #expect(Engine.isSignedIn(Data(#"{"loggedIn": false}"#.utf8)) == false)
    #expect(Engine.isSignedIn(Data("error: unknown command".utf8)) == nil)
    #expect(Engine.signInScript("/Users/o'neil/claude").contains(#"'/Users/o'\''neil/claude' auth login"#))
}

extension SharedAgentTests {
    /// Until an AI is chosen, nothing is started and nobody is taken for a Claude user.
    @MainActor @Test func nothingStartsBeforeAnAIIsChosen() async throws {
        let settings = AppSettings.shared, session = Session.shared, path = settings.claudePath, claude = try makeSilentClaude()
        Agent.shared.interrupt()
        (settings.claudePath, settings.mustChooseAI, Agent.sharesScreen) = (claude.path, true, false)
        defer {
            Agent.shared.interrupt(); Agent.clearHistory()
            (settings.claudePath, settings.mustChooseAI, session.phase, session.reply) = (path, false, .idle, nil)
            try? FileManager.default.removeItem(at: claude)
        }
        Agent.shared.prewarm()
        #expect(!Agent.shared.isRunning)
        #expect(throws: (any Error).self) { try settings.claudeEnvironment() }
        Agent.shared.send("What is on my screen?")
        #expect(await AppControl.waitUntil(5) { session.reply == AppSettings.noServiceChosen })
        #expect(!Agent.shared.isRunning)
        settings.mustChooseAI = false
        Agent.shared.prewarm()
        #expect(Agent.shared.isRunning)
    }
}

extension SharedAgentTests {
    /// The setup comes before the choice, and no AI may start behind it either.
    @MainActor @Test func aFirstStartWaitsForTheChoice() throws {
        let settings = AppSettings.shared, claude = try makeSilentClaude(), before = (settings.onboarded, settings.claudePath, settings.providerRaw), agent = Agent.shared
        agent.interrupt()
        defer {
            agent.interrupt(); Agent.clearHistory()
            (settings.onboarded, settings.claudePath, settings.providerRaw) = before
            UserDefaults.app.removeObject(forKey: "mustChooseAI")
            try? FileManager.default.removeItem(at: claude)
        }
        UserDefaults.app.removeObject(forKey: "mustChooseAI")
        (settings.onboarded, settings.claudePath) = (false, claude.path)
        settings.expectChoiceOfAI()
        agent.prewarm()
        #expect(settings.mustChooseAI && !agent.isRunning)
        // Chosen, but the setup is still open: the next start doesn't ask again.
        settings.mustChooseAI = false
        settings.expectChoiceOfAI()
        #expect(!settings.mustChooseAI)
        // What starts is what was chosen, and never Claude instead.
        settings.providerRaw = Provider.deepseek.rawValue
        #expect(settings.service?.url.host() == "api.deepseek.com")
        #expect(throws: (any Error).self) { try settings.claudeEnvironment() }   // there is no key yet
        agent.prewarm()
        #expect(!agent.isRunning)
        // Whoever has been using the app isn't asked.
        settings.providerRaw = Provider.claude.rawValue
        UserDefaults.app.removeObject(forKey: "mustChooseAI")
        settings.onboarded = true
        settings.expectChoiceOfAI()
        agent.prewarm()
        #expect(!settings.mustChooseAI && agent.isRunning)
    }
}

/// Pictures of the setup and the choice. Opt-in: AURAFALL_DRAW=folder swift test --filter drawsTheChoice
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_DRAW"] != nil)) func drawsTheChoice() async throws {
    let settings = AppSettings.shared, before = (settings.providerRaw, settings.claudePath)
    defer { (settings.providerRaw, settings.claudePath) = before }
    func draw(_ name: String, _ view: some View) async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.environmentObject(settings).tint(Brand.coral))
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(1500))
        window.setContentSize(window.contentView!.fittingSize)
        try await Task.sleep(for: .milliseconds(300))
        let view = window.contentView!, picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        try #require(picture.representation(using: .png, properties: [:])).write(to: URL(filePath: ProcessInfo.processInfo.environment["AURAFALL_DRAW"]!).appending(path: name + ".png"))
    }
    try await draw("setup", OnboardingView {})
    try await draw("choice", AIChoiceView {})
    for provider in Provider.allCases {
        settings.providerRaw = provider.rawValue
        try await draw("choice-\(provider.rawValue)", AIChoiceView(chosen: provider) {})
    }
}
