import SwiftUI

/// What a step does that the user may want to be asked about first. How strict each is, they choose in Settings › Confirmations.
enum ConfirmKind: String, CaseIterable, Identifiable {
    case sending, money, deleting, closing, agents, shortcuts, other

    enum Level: String, CaseIterable, Identifiable, Comparable {
        case never, countdown, ask
        var id: Self { self }
        var title: String { switch self { case .never: "Don't ask"; case .countdown: "Countdown"; case .ask: "Ask me" } }
        static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
    }

    var id: Self { self }
    var title: String {
        switch self {
        case .sending: "Sending"
        case .money: "Buying and money"
        case .deleting: "Deleting for good"
        case .closing: "Closing with unsaved work"
        case .agents: "Starting coding agents"
        case .shortcuts: "Starting my task shortcuts"
        case .other: "Anything else that can't be undone"
        }
    }
    var detail: String {
        switch self {
        case .sending: "Messages, emails, posts and comments"
        case .money: "Purchases, payments, subscriptions, transfers"
        case .deleting: "Files, chats or data that don't come back"
        case .closing: "Quitting apps or closing windows"
        case .agents: "Claude Code, Codex and Sentient jobs"
        case .shortcuts: "The numbers in Settings › Tasks"
        case .other: "Such as submitting a form or changing an account"
        }
    }
    var usual: Level {
        switch self {
        case .money, .deleting: .ask
        case .shortcuts: .never
        default: .countdown
        }
    }
    /// Only a clear yes counts for these: a cough can be heard as "okay", and nobody can take them back.
    var isStrict: Bool { self == .money || self == .deleting }

    /// Everything this step is. What Claude calls it is one of them, but it may have read a web page that wants a purchase to pass for a message,
    /// so what the description plainly says counts too. Words in quotes are only what a message says.
    static func all(claimed: ConfirmKind, in description: String) -> Set<ConfirmKind> {
        let text = description.replacing(#/“[^”]*”|"[^"]*"|「[^」]*」|‘[^’]*’/#, with: " ").lowercased()
        var found: Set = [claimed]
        if text.contains(#/\b(buy|buys|buying|purchase|purchases|purchasing|pay|pays|paying|payment|checkout|check out|subscribe|subscription|donate|donation|bid)\b|\bplace\b.*\border\b|\border (?!to\b|of\b)|\b(transfer|wire|send|move)\b.*(\bmoney\b|\bfunds\b|[$€£¥]\s?\d|\d\s?(dollars|euros|usd|yuan)\b)|[$€£]\s?\d|购买|买下|付款|支付|转账|下单|订阅|付费|充值/#) { found.insert(.money) }
        if text.contains(#/\b(delete|deletes|deleting|erase|erases|erasing|wipe|wipes|wiping|permanently|shred)\b|\bempty\b.*\b(trash|bin)\b|\bformat\b.*\b(disk|drive)\b|\brm\s+-|删除|删掉|清空|抹掉|永久/#) { found.insert(.deleting) }
        return found
    }
}

extension AppSettings {
    /// Only what the user has changed is kept, so that better defaults reach everybody else.
    private static let key = "confirmLevels"
    var confirmLevels: [ConfirmKind: ConfirmKind.Level] {
        get {
            let saved = UserDefaults.app.dictionary(forKey: Self.key) as? [String: String] ?? [:]
            return Dictionary(uniqueKeysWithValues: ConfirmKind.allCases.map { ($0, saved[$0.rawValue].flatMap(ConfirmKind.Level.init) ?? $0.usual) })
        }
        set {
            objectWillChange.send()
            UserDefaults.app.set(Dictionary(uniqueKeysWithValues: newValue.filter { $0.value != $0.key.usual }.map { ($0.key.rawValue, $0.value.rawValue) }), forKey: Self.key)
        }
    }
    /// The strictest of them counts.
    func confirmLevel(for kinds: Set<ConfirmKind>) -> ConfirmKind.Level { let levels = confirmLevels; return kinds.compactMap { levels[$0] }.max() ?? .ask }
}

/// Settings › Confirmations.
struct ConfirmSettings: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                ForEach(ConfirmKind.allCases) { kind in
                    Picker(selection: Binding { settings.confirmLevels[kind] ?? kind.usual } set: { settings.confirmLevels[kind] = $0 }) {
                        ForEach(ConfirmKind.Level.allCases.reversed()) { Text($0.title).tag($0) }
                    } label: {
                        Text(kind.title)
                        Text(kind.detail)
                        if kind.isStrict, settings.confirmLevels[kind] == .never { Text("Nobody can take this back.").foregroundStyle(Brand.ember) }
                    }
                }
            } header: { Text("Before it does something that matters") } footer: {
                Hint("Ask me waits for your yes. Countdown goes ahead by itself unless you say no.",
                     more: "Answer in your own words, such as “sure, go for it” or “nah, leave it”. For money and deleting only a clear yes counts. If a step is more than one of these, the strictest choice counts. Nobody can change this page by voice.")
            }
            Section {
                LabeledContent("Countdown") { Stepper("\(Int(settings.confirmSeconds)) s", value: $settings.confirmSeconds, in: AppSettings.confirmRange) }
                Toggle("Always ask when I'm on my phone or away", isOn: $settings.confirmsAway)
            } footer: { Hint("Then nothing counts down or goes ahead unseen.", more: "Task shortcuts keep their own choice above, as you set them up yourself.") }
        }
        .settingsPage("Confirmations")
    }
}
