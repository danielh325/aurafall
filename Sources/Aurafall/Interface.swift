import SwiftUI

/// The language of the app's own texts, and what it uses where nothing shows which one the user wants: alerts, or a request that is only a name.
/// What the user says is still answered in the language they said it in.
enum Interface {
    /// Only while pictures are drawn, see `drawSettings`.
    nonisolated(unsafe) static var forPictures: Language?
    /// Kept as it is in the settings; empty: the one of this Mac.
    static let choices = ["", Language.en.rawValue, Language.zh.rawValue]

    /// macOS lists the languages the user prefers, the first one first.
    static func ofMac(_ preferred: [String] = Locale.preferredLanguages) -> Language { preferred.first?.lowercased().hasPrefix("zh") == true ? .zh : .en }

    /// The words themselves are in the app, in Assets/zh-Hans.lproj. Texts of SwiftUI find them through the locale, all others through `text` and `tr`.
    static let bundles: [Language: Bundle] = Dictionary(uniqueKeysWithValues: [Language.en, .zh].compactMap { language in
        let folder = Bundle.main.bundleIdentifier != nil ? Bundle.main.resourceURL : URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Assets")   // tests aren't in the app
        return folder.flatMap { Bundle(path: $0.appending(path: language.locale.identifier + ".lproj").standardizedFileURL.path) }.map { (language, $0) }
    })

    /// For one that comes from elsewhere as a finished text, and may be used there for something else. English, if there is no translation.
    @MainActor static func text(_ english: String) -> String { translate(english, AppSettings.shared.ownLanguage) }
    static func translate(_ english: String, _ language: Language) -> String {
        guard language.isChinese else { return english }
        func find(_ key: String) -> String? { bundles[.zh].map { $0.localizedString(forKey: key, value: "\u{0}", table: nil) }.flatMap { $0 == "\u{0}" ? nil : $0 } }
        if let found = find(english) { return found }
        if english.contains(AppName.current), let found = find(english.replacingOccurrences(of: AppName.current, with: "%@")) { return found.replacingOccurrences(of: "%@", with: AppName.current) }
        return Language.zh.own(english)
    }

    /// One with a name in it that Claude is told too, in English: the name is left out to find it.
    @MainActor static func text(_ english: String, with name: String) -> String {
        let found = text(english.replacingOccurrences(of: name, with: "%@"))
        return found.replacingOccurrences(of: "%@", with: name)
    }
    @MainActor static func time(_ minutes: Int) -> String { StayAwakeRequest.spoken(minutes, inChinese: AppSettings.shared.ownLanguage.isChinese) }
    @MainActor static func clock(_ date: Date) -> String { ScheduledTask.clock(date, inChinese: AppSettings.shared.ownLanguage.isChinese) }
    @MainActor static func rule(_ rule: TeachRule) -> String {
        guard AppSettings.shared.ownLanguage.isChinese else { return rule.text }
        return (rule.isAlways ? "始终" : "当\(rule.when)") + "：\(rule.wish)"
    }

    /// After a change. What macOS adds itself, such as the Edit menu and file dialogs, follows once the app is opened again.
    @MainActor static func apply() {
        Language.standard = AppSettings.shared.ownLanguage
        if BarController.isInApp {
            if let chosen = Language(rawValue: AppSettings.shared.interfaceLanguage) { UserDefaults.standard.set([chosen.locale.identifier], forKey: "AppleLanguages") } else { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        }
        Agent.shared.restartWhenIdle()
    }
}

/// A text written for the app's own windows, in the language the user chose for them.
@MainActor func tr(_ text: String.LocalizationValue) -> String {
    let language = AppSettings.shared.ownLanguage
    return String(localized: text, bundle: Interface.bundles[language] ?? .main, locale: language.locale)
}

extension Language {
    var locale: Locale { Locale(identifier: isChinese ? "zh-Hans" : "en") }
    /// In itself, so that whoever ends up in the wrong one finds the way back.
    var ownName: String { isChinese ? "中文" : "English" }
}

extension AppSettings {
    var ownLanguage: Language { Interface.forPictures ?? Language(rawValue: interfaceLanguage) ?? (Bundle.main.bundleIdentifier == nil ? .en : Interface.ofMac()) }   // tests are the same on every Mac
}

/// Around each window, so that a change shows at once.
struct InOwnLanguage: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared
    func body(content: Content) -> some View { content.environment(\.locale, settings.ownLanguage.locale).id(settings.ownLanguage) }
}
extension View {
    func inOwnLanguage() -> some View { modifier(InOwnLanguage()) }
}

/// Settings › General.
struct InterfaceSettings: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Section {
            Picker("Language", selection: $settings.interfaceLanguage) {
                Text("Same as this Mac").tag("")
                ForEach([Language.en, .zh], id: \.self) { Text(verbatim: $0.ownName).tag($0.rawValue) }
            }
            .onChange(of: settings.interfaceLanguage) { Interface.apply() }
        } footer: {
            Hint("For everything you see here, and for replies when it can't tell which language you want.", more: "You can always speak English or Chinese and are answered in the same language, if “Understand Chinese” is on. Your phone has its own choice.")
        }
    }
}

extension Interface {
    /// Every page as a picture, in English and in Chinese. Changes no setting.
    @MainActor static func drawSettings(to folder: URL) {
        let pages: [(String, AnyView)] = [("general", AnyView(GeneralSettings())), ("confirmations", AnyView(ConfirmSettings())), ("voice", AnyView(VoiceCheckSettings())), ("teach", AnyView(TeachingSettings())), ("phone", AnyView(PhoneSettings())),
                                          ("awake", AnyView(StayAwakeSettings())), ("tasks", AnyView(TaskSettings())), ("usage", AnyView(UsageView())), ("backup", AnyView(Form { BackupSettings() }.settingsPage("Backup"))), ("appearance", AnyView(AppearanceSettings())), ("setup", AnyView(OnboardingView {}))]
        for language in [Language.en, .zh] {
            forPictures = language
            for (name, page) in pages {
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 1100), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = NSHostingView(rootView: page.environmentObject(AppSettings.shared).tint(Brand.coral).environment(\.locale, language.locale))
                window.layoutIfNeeded()
                RunLoop.main.run(until: Date() + 0.5)
                guard let view = window.contentView, let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: picture)
                try? picture.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "\(name)-\(language.rawValue).png"))
            }
        }
    }
}
