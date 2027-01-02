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

/// A deliberate press on an unlocked device. First use still needs the in-app disclosure.
nonisolated struct HandsFreeIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Start Hands-Free"
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @MainActor static var start: () async -> Bool = { false }
    @MainActor static var setup: () -> Void = {}

    @MainActor func perform() async throws -> some IntentResult {
        if await !Self.start() {
            try await continueInForeground(alwaysConfirm: false)
            Self.setup()
        }
        return .result()
    }
}

/// A late tap on Done must never start a new recording.
nonisolated struct FinishTalkIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Finish Talking"
    static let isDiscoverable = false
    @MainActor static var finish: () -> Void = {}

    @MainActor func perform() async throws -> some IntentResult {
        Self.finish()
        return .result()
    }
}

/// Only stop this phone's hands-free session. Never send /stop to the Mac.
nonisolated struct EndHandsFreeIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Turn Off Hands-Free"
    static let isDiscoverable = false
    @MainActor static var endListening: () -> Void = {}

    @MainActor func perform() async throws -> some IntentResult {
        Self.endListening()
        return .result()
    }
}

/// What the Lock Screen and the Dynamic Island show while the phone listens, waits for the Mac or speaks. Anyone can see it, so nothing of what was said.
nonisolated struct TalkActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Step: Codable { case standby, conversation, listening, working, asking, approval, paused, reconnecting, speaking }
        var step: Step
        var status: String
        var canEndHandsFree = false
    }
}
