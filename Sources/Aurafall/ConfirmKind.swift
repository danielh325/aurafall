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
    /// Where the user is when it comes up: at the Mac, or on a phone or away from both.
    enum Place: String { case mac, far }
    func usual(at place: Place) -> Level {
        switch (self, place) {
        case (.shortcuts, _): .never   // the user has set them up themselves
        case (.money, _), (.deleting, _), (_, .far): .ask
        default: .countdown
        }
    }
    /// Only a clear yes counts for these: a cough can be heard as "okay", and nobody can take them back.
    var isStrict: Bool { self == .money || self == .deleting }
    /// How strict it is for these, only the user can change, in Settings: a misheard sentence or somebody else's voice must never be able to.
    var isFixedByVoice: Bool { isStrict || self == .other }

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
    private static func key(_ place: ConfirmKind.Place) -> String { place == .mac ? "confirmLevels" : "farConfirmLevels" }
    private func levels(at place: ConfirmKind.Place) -> [ConfirmKind: ConfirmKind.Level] {
        let saved = UserDefaults.app.dictionary(forKey: Self.key(place)) as? [String: String] ?? [:]
        return Dictionary(uniqueKeysWithValues: ConfirmKind.allCases.map { ($0, saved[$0.rawValue].flatMap(ConfirmKind.Level.init) ?? $0.usual(at: place)) })
    }
    private func keep(_ levels: [ConfirmKind: ConfirmKind.Level], at place: ConfirmKind.Place) {
        objectWillChange.send()
        UserDefaults.app.set(Dictionary(uniqueKeysWithValues: levels.filter { $0.value != $0.key.usual(at: place) }.map { ($0.key.rawValue, $0.value.rawValue) }), forKey: Self.key(place))
    }
    /// At the Mac.
    var confirmLevels: [ConfirmKind: ConfirmKind.Level] { get { levels(at: .mac) } set { keep(newValue, at: .mac) } }
    /// On a phone, or with nobody at the Mac.
    var farConfirmLevels: [ConfirmKind: ConfirmKind.Level] { get { levels(at: .far) } set { keep(newValue, at: .far) } }

    /// The strictest of them counts. Anyone may be talking to a locked phone, so there nothing goes ahead by itself after a countdown, and money and deleting always ask.
    func confirmLevel(for kinds: Set<ConfirmKind>, at place: ConfirmKind.Place = .mac, isLocked: Bool = false) -> ConfirmKind.Level {
        let levels = levels(at: place), level = kinds.compactMap { levels[$0] }.max() ?? .ask
        return isLocked ? .ask : level
    }

    /// There used to be one switch for all of it: "Always ask when I'm on my phone or away". Whoever had it off wanted the same everywhere.
    func splitConfirmations() {
        guard let always = UserDefaults.app.object(forKey: "confirmsAway") as? Bool else { return }
        if !always { farConfirmLevels = confirmLevels }
        UserDefaults.app.removeObject(forKey: "confirmsAway")
    }
}

/// Settings › Confirmations.
struct ConfirmSettings: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            SettingsNote(.confirmations, "Choose which actions need your approval. You can set stricter rules when you use your phone.")
            Section {
                HStack(spacing: 8) {
                    Spacer()
                    ForEach(["At my Mac", "Phone or away"], id: \.self) { Text(Interface.text($0)).font(.caption).foregroundStyle(.secondary).frame(width: Self.width, alignment: .trailing) }
                }
                .accessibilityHidden(true)   // each choice says it itself
                ForEach(ConfirmKind.allCases) { kind in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Interface.text(kind.title))
                            Text(Interface.text(kind.detail)).font(.subheadline).foregroundStyle(.secondary)
                            if kind.isStrict, settings.confirmLevels[kind] == .never || settings.farConfirmLevels[kind] == .never { Text("Nobody can take this back.").font(.subheadline).foregroundStyle(Brand.ember) }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        picker(kind, "at my Mac", \.confirmLevels)
                        picker(kind, "on my phone or away", \.farConfirmLevels)
                    }
                }
            } header: { Text("Before it does something that matters") } footer: {
                Hint("Ask me waits for your yes. Countdown goes ahead by itself unless you say no.",
                     more: "Answer in your own words, such as “sure, go for it” or “nah, leave it”. For money and deleting only a clear yes counts. If a step is more than one of these, the strictest choice counts. By voice you can change the others, such as “stop asking me before sending messages”, but not these: buying and money, deleting for good, and anything else that can't be undone.")
            }
            Section {
                LabeledContent("Countdown") { Stepper("\(Int(settings.confirmSeconds)) s", value: $settings.confirmSeconds, in: AppSettings.confirmRange) }
            } footer: {
                Hint("A countdown is silent. On your phone it vibrates once and shows the seconds left.",
                     more: "While your phone is locked, it asks about everything, whatever is chosen here, as anyone could be talking to it. Instead of a countdown it also asks where nobody could see a countdown: with the phone's app closed, on an iPhone or in the web page.")
            }
        }
        .settingsPage("Confirmations")
    }

    private static let width: CGFloat = 112
    private func picker(_ kind: ConfirmKind, _ place: String, _ levels: ReferenceWritableKeyPath<AppSettings, [ConfirmKind: ConfirmKind.Level]>) -> some View {
        Picker("\(Interface.text(kind.title)), \(Interface.text(place))", selection: Binding { settings[keyPath: levels][kind] ?? .ask } set: { settings[keyPath: levels][kind] = $0 }) {
            ForEach(ConfirmKind.Level.allCases.reversed()) { Text(Interface.text($0.title)).tag($0) }
        }
        .labelsHidden()
        .frame(width: Self.width, alignment: .trailing)
    }
}
