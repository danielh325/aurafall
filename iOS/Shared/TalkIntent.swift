import ActivityKit
import AppIntents

/// Starts talking, or ends early when already listening. For Control Center, the Lock Screen, the Action button and Siri, also while the phone is locked.
nonisolated struct TalkIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Talk to Your Mac"
    static let description = IntentDescription("Listens, sends what you say to your Mac, and reads out the reply. Press again when you’re done talking.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]

    /// Set by the app, which is where the system runs this. False if the app has to be opened first.
    @MainActor static var talk: () async -> Bool = { false }

    @MainActor func perform() async throws -> some IntentResult {
        if await !Self.talk() {
            try await continueInForeground(alwaysConfirm: false)
            _ = await Self.talk()
        }
        return .result()
    }
}

nonisolated struct StopIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Your Mac"
    static let isDiscoverable = false

    @MainActor static var stop: () async -> Void = {}

    @MainActor func perform() async throws -> some IntentResult {
        await Self.stop()
        return .result()
    }
}

/// What the Lock Screen and the Dynamic Island show while the phone listens, waits for the Mac or speaks. Anyone can see it, so nothing of what was said.
nonisolated struct TalkActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Step: Codable { case standby, conversation, listening, working, asking }
        var step: Step
        var status: String
    }
}
