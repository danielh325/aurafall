import AppKit
import SwiftUI
import Testing
@testable import Aurafall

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
