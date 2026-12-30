import SwiftUI

/// The user's settings and what Teach learned, as a file to keep or take to another Mac. Only what is listed here ever goes into it or comes out of it:
/// no passwords, keys, phones or voice, and nothing that lets other people or phones in. The user picks which parts go into it.
@MainActor
enum SettingsFile {
    static let kind = "aurafall-settings", version = 1, maxBytes = 1_000_000
    private static let textLimit = 10_000

    /// What has to be told about a new value. The settings pages do this only while they are open.
    enum Effect: Hashable { case shortcut, language, voice, chinese, bar, claude, wake, alerts, usage, reactions, frames }

    /// What the user can choose to put in a file.
    enum Part: String, CaseIterable, Identifiable {
        case general = "General and appearance", voice = "Voice and language", ai = "AI", teach = "Teach", shortcuts = "Task shortcuts", awake = "Stay awake", alerts = "Chat alerts", notes = "Private notes"
        var id: Self { self }
        var detail: String {
            switch self {
            case .general: "Shortcut, speeds, confirmations, bar and reply colors"
            case .voice: "Voices, talking speed, wake name, sounds, Chinese"
            case .ai: "Which AI and model, without its key"
            case .teach: "Your rules and answers, what it learned from them, and learning from reactions"
            case .shortcuts: "The numbered ones, not tasks that are waiting"
            case .awake: "Time, lid, black screen and battery limit"
            case .alerts: "Which apps it tells you about"
            case .notes: "Custom instructions, memory and your comments on replies"
            }
        }
        /// Notes can say private things, so only if asked for.
        static let usual = Set(allCases).subtracting([.notes]), all = Set(allCases)
    }

    /// One thing an import would change.
    struct Change {
        let title, old, new: String
        /// It becomes part of Claude's instructions, so the user has to see all of it.
        var isInstruction = false
        var effect: Effect?
        /// What the user should know before saying yes.
        var note: String?
        /// Makes the change and returns what takes it back.
        let make: @MainActor () -> @MainActor () -> Void
    }
    struct Import { var changes: [Change] = [], skipped: [String] = [] }

    // MARK: What may be in it

    struct Item {
        let key, title: String
        var effect: Effect?
        var part = Part.general
        /// Whether Claude may change it when asked to, see `SettingsByName`.
        var isByName = true
        let get: @MainActor (AppSettings) -> Any
        /// Nil if this can't be a value of the setting.
        let change: @MainActor (Any, AppSettings) -> Change?
    }

    private static func item<Value: Equatable>(_ key: String, _ title: String, _ path: ReferenceWritableKeyPath<AppSettings, Value>, _ effect: Effect? = nil,
                                               show: @escaping (Value) -> String, write: @escaping (Value) -> Any = { $0 }, note: @escaping (_ old: Value, _ new: Value) -> String? = { _, _ in nil },
                                               read: @escaping (Any) -> Value?) -> Item {
        Item(key: key, title: title, effect: effect, get: { write($0[keyPath: path]) }) { raw, settings in
            guard let new = read(raw) else { return nil }
            return Change(title: title, old: show(settings[keyPath: path]), new: show(new), effect: effect, note: note(settings[keyPath: path], new)) {
                let old = settings[keyPath: path]
                settings[keyPath: path] = new
                return { settings[keyPath: path] = old }
            }
        }
    }
    private static func flag(_ key: String, _ title: String, _ path: ReferenceWritableKeyPath<AppSettings, Bool>, _ effect: Effect? = nil, whenOn note: String? = nil) -> Item {
        item(key, title, path, effect, show: { $0 ? "On" : "Off" }, note: { $1 ? note : nil }, read: bool)
    }
    private static func choice(_ key: String, _ title: String, _ path: ReferenceWritableKeyPath<AppSettings, String>, _ effect: Effect? = nil,
                               show: @escaping (String) -> String = { $0.capitalized }, isValid: @escaping (String) -> Bool) -> Item {
        item(key, title, path, effect, show: show) { ($0 as? String).flatMap { isValid($0) ? $0 : nil } }
    }

    static let items: [Item] = items(.general, [
        choice("language", "Language of the app", \.interfaceLanguage, .language, show: { Language(rawValue: $0)?.ownName ?? "Same as this Mac" }) { Interface.choices.contains($0) },
        choice("shortcut", "Shortcut", \.shortcutRaw, .shortcut, show: { $0 }) { ShortcutPreset(rawValue: $0) != nil },
        choice("actionSpeed", "Action speed", \.actionSpeedRaw) { ActionSpeed(rawValue: $0) != nil },
        item("mouseSpeed", "Mouse speed", \.mouseSpeed, show: { "\(Int(($0 * 100).rounded()))%" }) { raw in
            guard bool(raw) == nil, let speed = raw as? Double, (0...1).contains(speed) else { return nil }
            return speed
        },
        choice("replyBackground", "Reply background", \.replyBackgroundHex, show: { $0.isEmpty ? "Glass" : $0.capitalized }, isValid: isColor),
        choice("replyText", "Reply text", \.replyTextHex, show: { $0.isEmpty ? "Standard" : $0.capitalized }, isValid: isColor),
        choice("barPosition", "Bar position", \.barAnchor, .bar) { ["left", "center", "right"].contains($0) },
    ]) + items(.general, isByName: false, [
        item("pauseBeforeSending", "Countdown before it goes ahead", \.confirmSeconds, show: { "\(Int($0)) s" }, note: { $1 < $0 ? "You then have less time to cancel." : nil }) { raw in
            guard let seconds = whole(raw), AppSettings.confirmRange.contains(Double(seconds)) else { return nil }
            return Double(seconds)
        },
        confirmations("confirmations", "Confirmations at my Mac", \.confirmLevels, .mac),
        confirmations("confirmationsAway", "Confirmations on my phone or away", \.farConfirmLevels, .far),
        flag("keepScreenFrame", "Keep a recent screen frame during tasks", \.liveFrames, .frames),
    ]) + items(.voice, [
        flag("sendVoiceWhenIPause", "Send voice requests when I pause", \.voiceAutoSend),
        flag("listeningSounds", "Listening sounds", \.listeningSounds),
        choice("name", "Name it listens for", \.wakeName, show: { $0.isEmpty ? WakeName.standard : $0 }) { $0.count <= 40 && $0 == cleaned($0) && !$0.contains(where: \.isNewline) },
        flag("sayHiBack", "Say hi and bye back", \.greetsBack),
        flag("readRepliesAloud", "Read replies aloud", \.speakReplies, .voice),
        choice("voice", "Voice", \.voiceID, .voice, show: voiceName) { id in id.isEmpty || NaturalVoice.voices.contains { $0.id == id } || Speaker.voices().contains { $0.identifier == id } },
        choice("mandarinVoice", "Mandarin voice", \.mandarinVoiceID, .voice, show: ChineseVoice.name) { id in
            NaturalVoice.mandarinID(chosen: id) != nil || ChineseVoice.voices().contains { $0.identifier == id }
        },
        item("speechSpeed", "Speed of the voice", \.speechSpeed, show: Tempo.label) { raw in
            guard bool(raw) == nil, let speed = raw as? Double, Tempo.range.contains(speed) else { return nil }
            return speed
        },
        flag("understandChinese", "Understand Chinese", \.understandChinese, .chinese),
    ]) + items(.voice, isByName: false, [
        flag("listenForName", "Listen for its name", \.wakeByName, .wake, whenOn: "The microphone then stays on, and macOS may ask you to allow it."),
    ]) + items(.ai, [
        choice("model", "Model", \.speedTierRaw, .claude) { SpeedTier(rawValue: $0) != nil },
    ]) + items(.teach, isByName: false, [
        flag("learnFromReactions", "Learn from my reactions", \.logReactions, .reactions, whenOn: "It then keeps what you say about replies, on this Mac."),
        flag("tryOtherLengths", "Try other reply lengths", \.learnReplyLength),
    ]) + items(.awake, isByName: false, [
        item("awakeMinutes", "Stay awake for", \.awakeMinutes, show: { $0 == 0 ? "No limit" : StayAwakeRequest.spoken($0, inChinese: false) }) { whole($0).flatMap { (0...StayAwakeRequest.longest).contains($0) ? $0 : nil } },
        flag("awakeWithLidClosed", "Keep running when I close the lid", \.awakeWithLidClosed),
        flag("awakeBlackScreen", "Black screen when I start", \.awakeBlackScreen),
        item("awakeBattery", "Stay awake stops, on battery, at", \.awayBattery, show: { "\($0)%" }) { whole($0).flatMap { StayAwakeSettings.batteries.contains($0) ? $0 : nil } },
    ]) + items(.alerts, isByName: false, [
        flag("chatAlerts", "Tell me when any AI chat finishes", \.watchChats, .alerts),
        flag("quietHours", "Quiet hours", \.quietHours),
        item("quietFrom", "Quiet from", \.quietFrom, show: clock) { whole($0).flatMap { QuietHours.range.contains($0) ? $0 : nil } },
        item("quietTo", "Quiet until", \.quietTo, show: clock) { whole($0).flatMap { QuietHours.range.contains($0) ? $0 : nil } },
        flag("usageAlerts", "Tell me when my ChatGPT or Claude usage has reset", \.usageAlerts, .usage),
        item("chatAlertApps", "Apps it watches", \.watchedChatApps, .alerts, show: names, write: { apps in ChatApp.allCases.filter(apps.contains).map(\.rawValue) }) { raw in
            guard let given = raw as? [String] else { return nil }
            let apps = given.compactMap(ChatApp.init(rawValue:))
            return apps.count == given.count ? Set(apps) : nil
        },
    ])

    private static func items(_ part: Part, isByName: Bool = true, _ items: [Item]) -> [Item] {
        items.map { var item = $0; (item.part, item.isByName) = (part, isByName); return item }
    }
    private static func names(_ apps: Set<ChatApp>) -> String { apps.isEmpty ? "None" : ChatApp.allCases.filter(apps.contains).map(\.name).joined(separator: ", ") }
    private static func confirmations(_ key: String, _ title: String, _ path: ReferenceWritableKeyPath<AppSettings, [ConfirmKind: ConfirmKind.Level]>, _ place: ConfirmKind.Place) -> Item {
        item(key, title, path, show: { levels($0, at: place) },
             write: { levels in Dictionary(uniqueKeysWithValues: levels.map { ($0.key.rawValue, $0.value.rawValue) }) },
             note: { old, new in ConfirmKind.allCases.contains { (new[$0] ?? .ask) < (old[$0] ?? .ask) } ? "It then asks you less than now." : nil }) { raw in
            guard let given = raw as? [String: String] else { return nil }
            let levels = given.compactMap { kind, level in ConfirmKind(rawValue: kind).flatMap { k in ConfirmKind.Level(rawValue: level).map { (k, $0) } } }
            guard levels.count == given.count else { return nil }
            return Dictionary(uniqueKeysWithValues: ConfirmKind.allCases.map { ($0, $0.usual(at: place)) }).merging(Dictionary(uniqueKeysWithValues: levels)) { $1 }
        }
    }
    private static func levels(_ levels: [ConfirmKind: ConfirmKind.Level], at place: ConfirmKind.Place) -> String {
        let own = ConfirmKind.allCases.filter { levels[$0] != $0.usual(at: place) }.map { "\($0.title): \((levels[$0] ?? .ask).title)" }
        return own.isEmpty ? "Standard" : own.joined(separator: ", ")
    }
    private static func clock(_ minutes: Int) -> String { String(format: "%d:%02d", minutes / 60, minutes % 60) }
    private static func whole(_ raw: Any) -> Int? { bool(raw) == nil ? raw as? Int : nil }

    /// Each is checked as if it were made here.
    private static func rules(from raw: [Any]) -> [TeachRule] {
        let now = Date()
        var found: [TeachRule] = []
        for (n, one) in raw.prefix(1000).enumerated() {
            guard let one = one as? [String: Any], let section = (one["section"] as? String).flatMap(TeachRule.Section.init(rawValue:)), let when = one["when"] as? String, let wish = one["do"] as? String else { continue }
            let rule = TeachRule(section: section, when: cleaned(when), wish: cleaned(wish), isPaused: one["paused"].flatMap(bool) ?? false, changed: now.addingTimeInterval(Double(n - raw.count) / 1000)).tidied
            if rule.problem == nil, !found.contains(where: { $0.isSame(as: rule) }) { found.append(rule) }
        }
        return found
    }
    private static func list(_ rules: [TeachRule]) -> String {
        rules.sorted { $0.changed < $1.changed }.map { "\($0.section.title): \($0.text)\($0.isPaused ? " (paused)" : "")" }.joined(separator: "\n")
    }

    private static func isColor(_ text: String) -> Bool { text.isEmpty || text.count <= 20 && Color(hex: text) != nil }
    private static func voiceName(_ id: String) -> String {
        if id.isEmpty { return NaturalVoice.voices[0].name }
        return NaturalVoice.voices.first { $0.id == id }?.name ?? Speaker.voices().first { $0.identifier == id }.map(Speaker.label) ?? id
    }
    /// JSON's true and 1 are both numbers to Foundation.
    private static func bool(_ raw: Any) -> Bool? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
    /// Without characters that can't be seen, which could tell Claude something the user isn't shown. A few stay, as emoji and some languages need them.
    static func cleaned(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { c in
            if ["\u{200C}", "\u{200D}", "\u{FE0E}", "\u{FE0F}", "\n", "\t"].contains(c) { return true }
            return !c.properties.isDefaultIgnorableCodePoint && ![.control, .format].contains(c.properties.generalCategory)
        }))
    }

    // MARK: Export

    static func export(_ parts: Set<Part>, now: Date = Date()) throws -> Data {
        let settings = AppSettings.shared, teaching = Teaching.shared
        var file: [String: Any] = ["kind": kind, "version": version, "saved": now.ISO8601Format(),
                                   "settings": Dictionary(uniqueKeysWithValues: items.filter { parts.contains($0.part) }.map { ($0.key, $0.get(settings)) })]
        if parts.contains(.ai), let ai = AI(settings) { file["ai"] = ai.saved }
        var teach: [String: Any] = [:]
        if !teaching.lessons.isEmpty { teach["answers"] = teaching.lessons.map { ["situation": $0.id, "wanted": $0.wanted] as [String: Any] } }
        if !settings.reportGuide.isEmpty { teach["guide"] = settings.reportGuide }
        let rules = TeachRules.shared.all.sorted { $0.changed < $1.changed }
        if !rules.isEmpty { teach["rules"] = rules.map { ["section": $0.section.rawValue, "when": $0.when, "do": $0.wish, "paused": $0.isPaused] as [String: Any] } }
        if parts.contains(.teach), !teach.isEmpty {
            teach["briefReplies"] = settings.briefReplies
            file["teach"] = teach
        }
        if parts.contains(.shortcuts), !TaskShortcuts.shared.all.isEmpty, let shortcuts = try JSONSerialization.jsonObject(with: JSONEncoder().encode(TaskShortcuts.shared.all)) as? [Any] { file["shortcuts"] = shortcuts }
        if parts.contains(.notes) {
            var notes: [String: Any] = [:]
            if !settings.customInstructions.isEmpty { notes["customInstructions"] = settings.customInstructions }
            if !settings.memory.isEmpty { notes["memory"] = settings.memory }
            if !teaching.corrections.isEmpty { notes["corrections"] = teaching.corrections.map { ["request": $0.request, "reply": $0.reply, "comment": $0.comment] } }
            if !notes.isEmpty { file["notes"] = notes }
        }
        return try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// Which AI answers. The key never goes along.
    private struct AI: Equatable {
        let provider: Provider
        var address = "", model = ""

        /// Nil while none is chosen, or it isn't set up.
        @MainActor init?(_ settings: AppSettings) {
            guard !settings.mustChooseAI else { return nil }
            if settings.provider == .openRouter { model = settings.openRouterModel }
            if settings.provider != .other { provider = settings.provider; return }
            guard let service = settings.service else { return nil }
            (provider, address, model) = (.other, service.url.absoluteString, service.model)
        }

        @MainActor init?(_ saved: [String: Any]) {
            guard let provider = (saved["provider"] as? String).flatMap(Provider.init(rawValue:)) else { return nil }
            self.provider = provider
            if provider == .openRouter {
                guard let model = saved["model"] as? String, Provider.openRouterModels.contains(where: { $0.id == model }) else { return nil }
                self.model = model
            }
            guard provider == .other else { return }
            guard let address = saved["address"] as? String, let model = saved["model"] as? String, address.count <= 500, model.count <= 200, address == cleaned(address), model == cleaned(model),
                  let service = Service(address: address, model: model) else { return nil }
            (self.address, self.model) = (service.url.absoluteString, service.model)
        }

        var saved: [String: String] { ["provider": provider.rawValue, "address": address, "model": model].filter { !$0.value.isEmpty } }
        var text: String {
            switch provider {
            case .other: "\(address) (\(model))"
            case .openRouter: "\(provider.rawValue) (\(Provider.openRouterModels.first { $0.id == model }?.name ?? model))"
            default: provider.rawValue
            }
        }
        /// Pictures of the screen go there, so the user has to know.
        var note: String? {
            guard provider != .claude, let service = Service(address: provider.preset?.address ?? address, model: provider.preset?.model ?? model) else { return nil }
            return service.isLocal ? "A model on this Mac. It has to be running here." : "Your requests and pictures of your screen then go to \(service.url.host() ?? address)\(provider == .openRouter ? " and the maker of the model" : ""). Its key isn't in the file: add it in General."
        }

        @MainActor func use(_ settings: AppSettings) -> @MainActor () -> Void {
            let old = (settings.providerRaw, settings.serviceAddress, settings.serviceModel, settings.openRouterModel, settings.mustChooseAI)
            (settings.providerRaw, settings.mustChooseAI) = (provider.rawValue, false)
            if provider == .other { (settings.serviceAddress, settings.serviceModel) = (address, model) }
            if provider == .openRouter { settings.openRouterModel = model }
            return { (settings.providerRaw, settings.serviceAddress, settings.serviceModel, settings.openRouterModel, settings.mustChooseAI) = old }
        }
    }

    static func name(now: Date = Date()) -> String { "\(AppName.current) settings \(now.formatted(.iso8601.year().month().day())).json" }

    // MARK: Import

    static func read(_ url: URL) throws -> Import {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try read(try handle.read(upToCount: maxBytes + 1) ?? Data())
    }

    /// Checks everything and changes nothing.
    static func read(_ data: Data) throws -> Import {
        let settings = AppSettings.shared, teaching = Teaching.shared
        guard data.count <= maxBytes else { throw ToolError.failed("This file is too big to be settings.") }
        guard let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any], file["kind"] as? String == kind,
              let made = file["version"].flatMap({ bool($0) == nil ? $0 as? Int : nil }), made >= 1 else { throw ToolError.failed("This isn't a settings file, or it is damaged.") }
        guard made <= version else { throw ToolError.failed("This file is from a newer version. Update \(AppName.current) first.") }
        var found = Import()

        func section(_ name: String) -> [String: Any] {
            guard let raw = file[name] else { return [:] }
            if let section = raw as? [String: Any] { return section }
            found.skipped.append("“\(name)”: not readable")
            return [:]
        }
        func add(_ change: Change) { if change.old != change.new { found.changes.append(change) } }
        func text(_ raw: Any?, _ title: String, limit: Int, _ path: ReferenceWritableKeyPath<AppSettings, String>, also: @escaping @MainActor () -> @MainActor () -> Void = { {} }) {
            guard let raw else { return }
            guard let given = raw as? String, given.count <= limit else { return found.skipped.append("\(title): not text, or too long") }
            let new = cleaned(given)
            guard !new.isEmpty else { return }
            add(Change(title: title, old: settings[keyPath: path], new: new, isInstruction: true, effect: .claude) {
                let old = settings[keyPath: path], undo = also()
                settings[keyPath: path] = new
                return { settings[keyPath: path] = old; undo() }
            })
        }

        let values = section("settings")
        for item in items {
            guard let raw = values[item.key] else { continue }
            if let change = item.change(raw, settings) { add(change) } else {
                found.skipped.append(["voice", "mandarinVoice"].contains(item.key) && raw is String ? "\(item.title): not on this Mac" : "\(item.title): not a possible value")
            }
        }
        let unknown = Set(values.keys).subtracting(items.map(\.key)).count
        if unknown > 0 { found.skipped.append(unknown == 1 ? "1 setting that can't be imported" : "\(unknown) settings that can't be imported") }

        if file["ai"] != nil {
            if let ai = AI(section("ai")) {
                add(Change(title: "AI", old: AI(settings)?.text ?? "Not chosen yet", new: ai.text, effect: .claude, note: ai.note) { ai.use(settings) })
            } else { found.skipped.append("AI: not a possible one") }
        }

        let teach = section("teach")
        if let raw = teach["answers"] {
            let given = raw as? [Any] ?? [], lessons = lessons(from: given)
            if lessons.count < max(given.count, 1) { found.skipped.append("Teach answers: \(raw is [Any] ? "\(given.count - lessons.count)" : "all") not readable") }
            if !lessons.isEmpty {
                add(Change(title: "Teach answers", old: list(teaching.lessons), new: list(lessons), isInstruction: true, effect: .claude) { teaching.replace(lessons: lessons) })
            }
        }
        // How well the guide did in the test says nothing about another one.
        text(teach["guide"], "What Teach learned", limit: textLimit, \.reportGuide) { teaching.forgetFit() }
        // Added to those there are, like shortcuts.
        if let raw = teach["rules"] {
            let given = raw as? [Any] ?? [], store = TeachRules.shared, now = store.all, read = rules(from: given)
            if read.count < max(given.count, 1) { found.skipped.append("Rules: \(raw is [Any] ? "\(given.count - read.count)" : "all") not readable") }
            let new = now + read.filter { rule in !now.contains { $0.isSame(as: rule) } }
            if new.count > now.count {
                add(Change(title: "Rules", old: list(now), new: list(new), isInstruction: true) {
                    store.replace(with: new)
                    return { store.replace(with: now) }
                })
            }
        }
        if let raw = teach["briefReplies"] {
            func show(_ brief: String) -> String { ["done": "“Done.”", "silent": "Nothing"][brief] ?? "A full reply" }
            let item = choice("briefReplies", "After quick things it says", \.briefReplies, .claude, show: show) { Teaching.Brief(rawValue: $0) != nil }
            if let change = item.change(raw, settings) { add(change) } else { found.skipped.append("\(item.title): not a possible value") }
        }

        // Added to those there are; only a number in both is replaced. Nothing starts.
        if let raw = file["shortcuts"] {
            let given = raw as? [Any] ?? [], store = TaskShortcuts.shared, now = store.all, read = shortcuts(from: given, over: now)
            if read.count < max(given.count, 1) { found.skipped.append("Shortcuts: \(raw is [Any] ? "\(given.count - read.count)" : "all") not readable") }
            let numbers = Set(read.map(\.number)), new = (now.filter { !numbers.contains($0.number) } + read).sorted { $0.number < $1.number }
            if !read.isEmpty {
                add(Change(title: "Shortcuts", old: list(now), new: list(new), isInstruction: true) {
                    store.replace(with: new)
                    return { store.replace(with: now) }
                })
            }
        }

        let notes = section("notes")
        text(notes["customInstructions"], "Custom instructions", limit: textLimit, \.customInstructions)
        text(notes["memory"], "Memory", limit: Tools.memoryLimit, \.memory)
        if let raw = notes["corrections"] {
            let given = raw as? [Any] ?? [], corrections = corrections(from: given)
            if corrections.count < max(given.count, 1) { found.skipped.append("Corrections: some or all not readable") }
            if !corrections.isEmpty {
                add(Change(title: "Corrections to replies", old: list(teaching.corrections), new: list(corrections), isInstruction: true, effect: .claude) { teaching.replace(corrections: corrections) })
            }
        }
        return found
    }

    /// The questions are the app's own; the file only says which one and what the user wanted to hear.
    private static func lessons(from raw: [Any]) -> [Teaching.Lesson] {
        var found: [Int: Teaching.Lesson] = [:]
        for case let answer as [String: Any] in raw {
            guard let id = answer["situation"] as? Int, let situation = Situation.with(id), found[id] == nil, let wanted = answer["wanted"] as? String, wanted.count <= Teaching.wantedLimit else { continue }
            found[id] = .init(id: id, request: situation.request, facts: situation.facts, wanted: cleaned(wanted).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return found.values.sorted { $0.id < $1.id }
    }
    private static func corrections(from raw: [Any]) -> [Teaching.Correction] {
        raw.prefix(Teaching.keptCorrections).compactMap { raw in
            guard let one = raw as? [String: Any], let request = one["request"] as? String, let reply = one["reply"] as? String, let comment = one["comment"] as? String,
                  !comment.isEmpty, request.count <= 200, reply.count <= 300, comment.count <= 200 else { return nil }
            return .init(request: cleaned(request), reply: cleaned(reply), comment: cleaned(comment))
        }
    }
    /// Each is checked as if it were made here. One that is the same as the one under its number here stays that one.
    private static func shortcuts(from raw: [Any], over now: [TaskShortcut]) -> [TaskShortcut] {
        var found: [Int: TaskShortcut] = [:]
        for one in raw.prefix(TaskShortcut.numbers.count) {
            guard JSONSerialization.isValidJSONObject(one), let data = try? JSONSerialization.data(withJSONObject: one), var shortcut = (try? JSONDecoder().decode(TaskShortcut.self, from: data))?.tidied,
                  found[shortcut.number] == nil, shortcut.action.count <= ScheduledTask.textLimit, shortcut.problem() == nil else { continue }
            shortcut.action = cleaned(shortcut.action)
            if case .condition(let text) = shortcut.when { shortcut.when = .condition(cleaned(text)) }
            if let message = shortcut.message { shortcut.message = .init(text: cleaned(message.text), app: cleaned(message.app), chat: cleaned(message.chat)) }
            let here = now.first { $0.number == shortcut.number }
            shortcut.id = here.flatMap { var same = shortcut; same.id = $0.id; return same == $0 ? $0.id : nil } ?? UUID()
            found[shortcut.number] = shortcut
        }
        return found.values.sorted { $0.number < $1.number }
    }
    private static func list(_ shortcuts: [TaskShortcut]) -> String {
        shortcuts.map { $0.readBack(in: .en) }.joined(separator: "\n\n")
    }
    private static func list(_ lessons: [Teaching.Lesson]) -> String {
        lessons.map { "\($0.request) (\($0.facts))\n→ \($0.wanted.isEmpty ? "Nothing" : $0.wanted)" }.joined(separator: "\n\n")
    }
    private static func list(_ corrections: [Teaching.Correction]) -> String {
        corrections.map { "“\($0.comment)”\nAsked: \($0.request)\nReply: \($0.reply)" }.joined(separator: "\n\n")
    }
}

/// Makes the changes of an import, and takes them back.
@MainActor
final class SettingsImport: ObservableObject {
    static let shared = SettingsImport()
    /// What takes the last import back. Gone once the app quits.
    @Published private(set) var undo: (() throws -> Void)?
    var tell: (Set<SettingsFile.Effect>) -> Void = SettingsImport.apply   // tests must not take the user's shortcut

    func make(_ found: SettingsFile.Import) throws {
        try checkTeaching()
        let effects = Set(found.changes.compactMap(\.effect)), undos = found.changes.map { $0.make() }
        tell(effects)
        undo = { [weak self] in
            try self?.checkTeaching()
            undos.reversed().forEach { $0() }
            self?.undo = nil
            self?.tell(effects)
        }
    }

    /// It would end by writing its own guide over the imported one.
    private func checkTeaching() throws {
        if Teaching.shared.isLearning { throw ToolError.failed("\(AppName.current) is learning from your Teach answers right now. Try again when it's done.") }
    }

    static func apply(_ effects: Set<SettingsFile.Effect>) {
        let settings = AppSettings.shared
        if effects.contains(.language) { Interface.apply() }
        if effects.contains(.shortcut) { Hotkey.shared.register(settings.shortcut) }
        if effects.contains(.voice) { Speaker.shared.warmUp() }
        if effects.contains(.chinese) { ChineseSpeech.shared.applySetting() }
        if effects.contains(.bar) { BarController.shared.moveToAnchor() }
        if effects.contains(.wake) { Voice.shared.updateStandby() }
        if effects.contains(.alerts) { ChatScan.shared.applySetting() }
        if effects.contains(.usage) { UsageAlerts.shared.applySetting() }
        if effects.contains(.reactions) { ReactionLog.shared.applySetting() }
        if effects.contains(.frames), !settings.liveFrames { ScreenCapture.shared.stopStream() }
        if effects.contains(.claude) { Agent.shared.restartWhenIdle() }
    }
}
