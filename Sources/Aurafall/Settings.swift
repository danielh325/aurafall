import SwiftUI

/// How quickly the agent moves through actions (pause after each action).
enum ActionSpeed: String, CaseIterable, Identifiable {
    case deliberate = "Deliberate", balanced = "Balanced", fast = "Fast"
    var id: String { rawValue }
    var settleDelay: TimeInterval {
        switch self { case .deliberate: 0.6; case .balanced: 0.15; case .fast: 0.05 }
    }
}

/// Model tier. "Default" is quick and accurate; "Smartest" thinks harder.
enum SpeedTier: String, CaseIterable, Identifiable {
    case standard = "Default", smartest = "Smartest"
    var id: String { rawValue }
    var model: String {
        switch self { case .standard: "sonnet"; case .smartest: "opus" }
    }
    /// Less hidden reasoning per step is the biggest latency win for UI driving.
    var effort: String {
        switch self { case .standard: "low"; case .smartest: "medium" }
    }
}

extension UserDefaults {
    /// Everything the app remembers. Each test run has its own: those running at the same time would change each other's.
    static let app = Bundle.main.bundleIdentifier != nil ? standard
        : UserDefaults(suiteName: (onGitHub ? "" : NSTemporaryDirectory()) + "aurafall-\(UUID())")!   // process numbers come round again, and with them the settings of an old run
    /// On GitHub's Macs a store in the temporary folder stops taking new values after about four minutes. One with a plain name doesn't, but leaves a file in Preferences.
    private static let onGitHub = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @AppStorage("liveFrames", store: .app) var liveFrames = true
    @AppStorage("mouseSpeed", store: .app) var mouseSpeed: Double = 0.85          // 0 = slow, 1 = instant
    @AppStorage("actionSpeed", store: .app) var actionSpeedRaw = ActionSpeed.fast.rawValue
    @AppStorage("speedTier", store: .app) var speedTierRaw = SpeedTier.standard.rawValue
    @AppStorage("provider", store: .app) var providerRaw = Provider.claude.rawValue
    @AppStorage("serviceAddress", store: .app) var serviceAddress = ""            // for `Provider.other`; its key is in the Keychain
    @AppStorage("serviceModel", store: .app) var serviceModel = ""
    @AppStorage("openRouterModel", store: .app) var openRouterModel = Provider.openRouterModels[0].id
    @AppStorage("customInstructions", store: .app) var customInstructions = ""
    @AppStorage("confirmSeconds", store: .app) var confirmSeconds: Double = 10
    static let confirmRange = 2.0...15
    @AppStorage("replyBackground", store: .app) var replyBackgroundHex = ""      // empty = glass
    @AppStorage("replyText", store: .app) var replyTextHex = ""                  // empty = primary
    @AppStorage("voiceAutoSend", store: .app) var voiceAutoSend = true
    @AppStorage("listeningSounds", store: .app) var listeningSounds = true        // when it begins and stops listening
    @AppStorage("wakeByName", store: .app) var wakeByName = false                 // the microphone stays on, so only if asked for
    @AppStorage("greetsBack", store: .app) var greetsBack = true                  // says hi when it hears its name, and bye
    @AppStorage("wakeName", store: .app) var wakeName = WakeName.standard
    @AppStorage("onlyMyVoice", store: .app) var onlyMyVoice = false               // ignore requests from other voices
    @AppStorage("learnFromRequests", store: .app) var learnFromRequests = false
    @AppStorage("alsoGuests", store: .app) var alsoGuests = false                 // except from people whose voices the owner added
    @AppStorage("speakReplies", store: .app) var speakReplies = true
    @AppStorage("voiceID", store: .app) var voiceID = ""                          // empty = best installed voice
    @AppStorage("mandarinVoiceID", store: .app) var mandarinVoiceID = ""          // empty = Kokoro's first, see `NaturalVoice.mandarinVoices`
    @AppStorage("speechSpeed", store: .app) var speechSpeed = 1.0                 // see `Tempo`
    @AppStorage("phoneLink", store: .app) var phoneLink = false                   // lets paired phones control this Mac
    @AppStorage("directLink", store: .app) var directLink = false                 // phones reach this Mac without Tailscale
    @AppStorage("speaksMandarin", store: .app) private var speaksMandarin = false
    /// What the user has said, or else whether this Mac is to understand Mandarin. Then some of the sentences to read aloud are in Mandarin.
    var readsMandarin: Bool { get { UserDefaults.app.object(forKey: "speaksMandarin") == nil ? understandChinese : speaksMandarin } set { speaksMandarin = newValue } }
    @AppStorage("readSentences", store: .app) private var readSentencesList = ""
    /// Those that were read aloud lately, so that the next round has others.
    var readSentences: [String] { get { readSentencesList.split(separator: "\n").map(String.init) } set { readSentencesList = newValue.joined(separator: "\n") } }
    @AppStorage("understandChinese", store: .app) var understandChinese = false   // speech from phones set to Chinese
    @AppStorage("usageAlerts", store: .app) var usageAlerts = false               // tell when a used-up plan starts afresh, see `UsageAlerts`
    @AppStorage("interfaceLanguage", store: .app) var interfaceLanguage = ""     // empty = the one of this Mac, see `Interface`
    @AppStorage("quietHours", store: .app) var quietHours = false                 // no sound by itself between these two, in minutes since midnight
    @AppStorage("quietFrom", store: .app) var quietFrom = 23 * 60
    @AppStorage("quietTo", store: .app) var quietTo = 9 * 60
    @AppStorage("watchChats", store: .app) var watchChats = false                 // tell when any AI chat on this Mac has finished, see `ChatScan`
    @AppStorage("watchedChatApps", store: .app) private var watchedChatAppsRaw = ""
    var watchedChatApps: Set<ChatApp> {
        get { Set(watchedChatAppsRaw.split(separator: ",").compactMap { ChatApp(rawValue: String($0)) }) }
        set { watchedChatAppsRaw = ChatApp.allCases.filter(newValue.contains).map(\.rawValue).joined(separator: ",") }
    }
    @AppStorage("onboarded", store: .app) var onboarded = false
    @AppStorage("mustChooseAI", store: .app) var mustChooseAI = false            // from the very first start until an AI is chosen. Nobody is assumed to use Claude.
    @AppStorage("claudePath", store: .app) var claudePath = ""
    @AppStorage("reportGuide", store: .app) var reportGuide = ""                  // how the user wants to be told things, learned by `Teaching`
    @AppStorage("learnReplyLength", store: .app) var learnReplyLength = true     // only does anything along with logReactions
    @AppStorage("replyLengthSince", store: .app) var replyLengthSince = 0.0
    /// Replies given with a learned length and with today's, by day.
    var replyLengthShown: [String: Int] {
        get { UserDefaults.app.dictionary(forKey: "replyLengthShown") as? [String: Int] ?? [:] }
        set { objectWillChange.send(); UserDefaults.app.set(newValue, forKey: "replyLengthShown") }
    }
    @AppStorage("briefReplies", store: .app) var briefReplies = Teaching.Brief.full.rawValue
    @AppStorage("timingLog", store: .app) var timingLog = false                   // how long requests take, see `TimingLog`
    @AppStorage("timingLogDays", store: .app) var timingLogDays = 90
    @AppStorage("logReactions", store: .app) var logReactions = false             // learn from what the user says about results, see `ReactionLog`
    @AppStorage("memory", store: .app) var memory = ""                            // notes the agent saved via `remember`
    @AppStorage("barAnchor", store: .app) var barAnchor = "center"               // left | center | right (top of screen)
    @AppStorage("shortcut", store: .app) var shortcutRaw = ShortcutPreset.controlSpace.rawValue
    @AppStorage("awayHours", store: .app) var awayHours: Double = 12          // for "turn on away mode"
    @AppStorage("awakeMinutes", store: .app) var awakeMinutes = 120             // 0: no limit
    @AppStorage("awakeWithLidClosed", store: .app) var awakeWithLidClosed = false
    @AppStorage("awakeBlackScreen", store: .app) var awakeBlackScreen = false
    @AppStorage("awayBattery", store: .app) var awayBattery = 20
    @AppStorage("usageWeekStart", store: .app) var usageWeekStart: Double = 0
    @AppStorage("usageWeekSeconds", store: .app) var usageWeekSeconds: Double = 0
    @AppStorage("usageWeekCost", store: .app) var usageWeekCost: Double = 0
    @AppStorage("usageWeekTokens", store: .app) var usageWeekTokens: Int = 0

    var actionSpeed: ActionSpeed { ActionSpeed(rawValue: actionSpeedRaw) ?? .fast }
    var speedTier: SpeedTier { SpeedTier(rawValue: speedTierRaw) ?? .standard }
    var shortcut: ShortcutPreset { ShortcutPreset(rawValue: shortcutRaw) ?? .controlSpace }

    /// Seconds an animated cursor move takes for the current mouse-speed slider.
    var mouseMoveDuration: TimeInterval { max(0, (1 - mouseSpeed) * 0.5) }

    var replyBackground: Color? { replyBackgroundHex.isEmpty ? nil : Color(hex: replyBackgroundHex) }
    var replyText: Color { replyTextHex.isEmpty ? .primary : (Color(hex: replyTextHex) ?? .primary) }

    /// For the start of the app, before anything else: a new user hasn't chosen an AI yet, so none may start, not even during the setup.
    func expectChoiceOfAI() {
        if !onboarded, UserDefaults.app.object(forKey: "mustChooseAI") == nil { mustChooseAI = true }
    }

    func recordUsage(seconds: Double, cost: Double, tokens: Int) {
        let week: Double = 7 * 24 * 3600
        let now = Date().timeIntervalSince1970
        if now - usageWeekStart > week {
            usageWeekStart = now; usageWeekSeconds = 0; usageWeekCost = 0; usageWeekTokens = 0
        }
        usageWeekSeconds += seconds; usageWeekCost += cost; usageWeekTokens += tokens
    }
}

extension Color {
    /// Accepts "#RRGGBB", "RRGGBB", or a CSS-ish color name ("black", "yellow" …).
    init?(hex raw: String) {
        let named: [String: String] = [
            "black": "000000", "white": "FFFFFF", "red": "FF3B30", "orange": "FF9500",
            "yellow": "FFCC00", "green": "34C759", "mint": "00C7BE", "teal": "30B0C7",
            "cyan": "32ADE6", "blue": "007AFF", "indigo": "5856D6", "purple": "AF52DE",
            "pink": "FF2D55", "brown": "A2845E", "gray": "8E8E93", "grey": "8E8E93",
        ]
        var s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if let n = named[s] { s = n }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}
