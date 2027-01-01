import AppIntents

struct Shortcuts: AppShortcutsProvider {
    static let shortcutTileColor = ShortcutTileColor.orange
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TalkIntent(), phrases: ["Talk to \(.applicationName)", "Ask \(.applicationName)"], shortTitle: "Talk to Mac", systemImageName: "mic.fill")
    }
}

/// A Shortcut can accept text or URLs from the share sheet. Always present the
/// same confirmation and privacy disclosure as a scanned link, even on a paired phone.
struct SharePairingLink: AppIntent {
    static let title: LocalizedStringResource = "Review Jarvis Pairing Link"
    static let description = IntentDescription("Use a link shared with Shortcuts to review a Mac connection in Jarvis.")
    static let supportedModes: IntentModes = .foreground
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Pairing Link") var link: String

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let parsed = PairingLink(in: link) else { return .result(dialog: "This isn’t a code from Aurafall.") }
        Phone.shared.sharedPair = parsed
        return .result(dialog: "Review the connection in Jarvis.")
    }
}
