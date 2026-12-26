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

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    @AppStorage("mouseSpeed") var mouseSpeed: Double = 0.85          // 0 = slow, 1 = instant
    @AppStorage("actionSpeed") var actionSpeedRaw = ActionSpeed.fast.rawValue
    @AppStorage("speedTier") var speedTierRaw = SpeedTier.standard.rawValue
    @AppStorage("customInstructions") var customInstructions = ""
    @AppStorage("confirmSeconds") var confirmSeconds: Double = 4
    @AppStorage("replyBackground") var replyBackgroundHex = ""      // empty = glass
    @AppStorage("replyText") var replyTextHex = ""                  // empty = primary
    @AppStorage("voiceAutoSend") var voiceAutoSend = true
    @AppStorage("wakeByName") var wakeByName = false                 // the microphone stays on, so only if asked for
    @AppStorage("wakeName") var wakeName = WakeName.standard
    @AppStorage("speakReplies") var speakReplies = true
    @AppStorage("voiceID") var voiceID = ""                          // empty = best installed voice
    @AppStorage("onboarded") var onboarded = false
    @AppStorage("claudePath") var claudePath = ""
    @AppStorage("reportGuide") var reportGuide = ""                  // how the user wants to be told things, learned by `Teaching`
    @AppStorage("briefReplies") var briefReplies = Teaching.Brief.full.rawValue
    @AppStorage("memory") var memory = ""                            // notes the agent saved via `remember`
    @AppStorage("barAnchor") var barAnchor = "center"               // left | center | right (top of screen)
    @AppStorage("shortcut") var shortcutRaw = ShortcutPreset.controlSpace.rawValue
    @AppStorage("usageWeekStart") var usageWeekStart: Double = 0
    @AppStorage("usageWeekSeconds") var usageWeekSeconds: Double = 0
    @AppStorage("usageWeekCost") var usageWeekCost: Double = 0
    @AppStorage("usageWeekTokens") var usageWeekTokens: Int = 0

    var actionSpeed: ActionSpeed { ActionSpeed(rawValue: actionSpeedRaw) ?? .fast }
    var speedTier: SpeedTier { SpeedTier(rawValue: speedTierRaw) ?? .standard }
    var shortcut: ShortcutPreset { ShortcutPreset(rawValue: shortcutRaw) ?? .controlSpace }

    /// Seconds an animated cursor move takes for the current mouse-speed slider.
    var mouseMoveDuration: TimeInterval { max(0, (1 - mouseSpeed) * 0.5) }

    var replyBackground: Color? { replyBackgroundHex.isEmpty ? nil : Color(hex: replyBackgroundHex) }
    var replyText: Color { replyTextHex.isEmpty ? .primary : (Color(hex: replyTextHex) ?? .primary) }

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
