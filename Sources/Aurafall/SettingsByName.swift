import Foundation

/// The app's own settings, changed by name: "talk faster", "move the bar to the left". It can't see or click its own windows, which also keeps it away from
/// its safety settings and its own questions. Only some of what a settings file may hold can be changed here, and only after the user's yes.
@MainActor
enum SettingsByName {
    static let toolName = "change_settings"
    /// The colors have a tool of their own.
    private static let left: Set<String> = ["replyBackground", "replyText"]
    private static var items: [SettingsFile.Item] { SettingsFile.items.filter { $0.isByName && !left.contains($0.key) } }
    static var tell: (Set<SettingsFile.Effect>) -> Void = SettingsImport.apply   // tests must not take the user's shortcut

    static let definition: [String: Any] = tool(toolName,
        "Change \(AppName.current)'s own settings, for \"talk faster\", \"move your bar to the left\" or \"stop reading replies aloud\". The user is asked once and has to say yes, so don't ask yourself. "
        + "Without settings it returns what they are now, and the voices there are. confirmations is for \"stop asking me before sending messages\" or \"always ask me before you close something\". "
        + "All other settings, such as permissions, phones, whose voice counts and what it asks before paying, deleting or anything else that can't be undone, only the user can change, in Settings.", [
            "settings": ["type": "object", "description": "all that the request changes, as {<setting>: <new value>}. "
                + "speechSpeed: how fast it talks, 0.5–2 (1 is normal); mouseSpeed: 0–1; for both \"+0.25\" or \"-0.25\" means that much more or less than now. barPosition: left, center or right. "
                + "true or false: readRepliesAloud, sendVoiceWhenIPause, listeningSounds, sayHiBack, understandChinese. actionSpeed: Deliberate, Balanced or Fast. model: Default or Smartest. "
                + "language: of its own texts and of replies when it can't tell, en, zh or \"\" for the Mac's. name: what it listens for. voice, mandarinVoice: a voice's name. shortcut: \(ShortcutPreset.allCases.map(\.rawValue).joined(separator: ", "))"] as [String: Any],
            "confirmations": ["type": "object", "description": "what the user wants to be asked about first, as {<kind>: <level>}, only for the kinds they name. "
                + "Kinds: \(open.map { "\($0.rawValue) (\($0.detail))" }.joined(separator: "; ")). Levels: never (just do it), countdown (it goes ahead unless they say no), ask (wait for a yes)"] as [String: Any],
            "where": prop("string", "for confirmations: mac, away (on their phone or away) or both. Leave it out unless they say; then it is for where they are now"),
        ])

    static func handle(_ a: [String: Any]) async throws -> ToolResult {
        guard !TaskScheduler.shared.isActing else { throw ToolError.failed("A scheduled task can't change settings.") }
        let wishes = a["settings"] as? [String: Any] ?? [:], levels = a["confirmations"] as? [String: Any] ?? [:]
        guard !wishes.isEmpty || !levels.isEmpty else { return ToolResult(text: list()) }
        let changes = try changes(for: wishes) + confirmations(levels, at: a["where"] as? String)
        guard !changes.isEmpty else { return ToolResult(text: "Nothing to change: it is set that way already.") }
        let question = question(changes, inChinese: TaskScheduler.shared.language.isChinese)
        guard await Session.shared.confirm(question, seconds: PhoneLink.confirmSeconds, takesYes: true, asTask: true, spoken: question) else {
            return ToolResult(text: "Nothing changed: the user didn't say yes. Only if their next message says what they want instead, call this again; otherwise leave it.", isError: true)
        }
        changes.forEach { _ = $0.change.make() }
        tell(Set(changes.compactMap(\.change.effect)))
        return ToolResult(text: "Changed. " + changes.map { "\($0.change.title): \($0.change.new) (before: \($0.change.old))." }.joined(separator: " "))
    }

    /// Checks everything and changes nothing. One that can't be is an error for all of them, so that the user isn't asked about half of what they said.
    static func changes(for wishes: [String: Any]) throws -> [(key: String, change: SettingsFile.Change)] {
        let settings = AppSettings.shared, unknown = wishes.keys.filter { key in !items.contains { $0.key == key } }.sorted()
        guard unknown.isEmpty else {
            throw ToolError.invalid("Nothing changed. \(unknown.joined(separator: ", ")) can't be changed here. These can: \(items.map(\.key).joined(separator: ", ")). Anything else the user has to change themselves in Settings; tell them so.")
        }
        return try items.compactMap { item in
            guard let wish = wishes[item.key] else { return nil }
            guard let change = item.change(value(wish, for: item, now: item.get(settings)), settings) else {
                throw ToolError.invalid("Nothing changed. \(item.key) can't be \(wish)." + (names(for: item.key).map { " There are: \($0.map(\.name).joined(separator: ", "))." } ?? ""))
            }
            return change.old == change.new ? nil : (item.key, change)
        }
    }

    // MARK: What it asks first

    /// The ones that can be changed by voice. The others are for the user's own hands, as nobody can take back what follows from a misheard sentence.
    private static var open: [ConfirmKind] { ConfirmKind.allCases.filter { !$0.isFixedByVoice } }

    /// The same way as the page in Settings, for one place or both.
    static func confirmations(_ wishes: [String: Any], at place: String?) throws -> [(key: String, change: SettingsFile.Change)] {
        guard !wishes.isEmpty else { return [] }
        let session = Session.shared, settings = AppSettings.shared
        guard !session.isPhoneLocked else { throw ToolError.failed("Nothing changed: the phone is locked, and anyone near it could have said that. Tell the user to unlock it first.") }
        let isFar = PhoneLink.shared.origin != nil || Away.isUserGone(), places: [ConfirmKind.Place]
        switch place?.lowercased() {
        case nil, "": places = [isFar ? .far : .mac]
        case "mac": places = [.mac]
        case "away": places = [.far]
        case "both": places = [.mac, .far]
        default: throw ToolError.invalid("Nothing changed. where has to be mac, away or both.")
        }
        var new: [(ConfirmKind, ConfirmKind.Level)] = []
        for (name, raw) in wishes.sorted(by: { $0.key < $1.key }) {
            guard let kind = ConfirmKind(rawValue: name) else { throw ToolError.invalid("Nothing changed. There is no kind \(name). There are: \(open.map(\.rawValue).joined(separator: ", ")).") }
            guard !kind.isFixedByVoice else { throw ToolError.failed("Nothing changed. “\(kind.title)” can't be changed by voice, only by the user's own hand in Settings › Confirmations. Tell them so.") }
            guard let level = (raw as? String).flatMap(ConfirmKind.Level.init) else { throw ToolError.invalid("Nothing changed. \(name) has to be never, countdown or ask.") }
            new.append((kind, level))
        }
        return places.flatMap { place -> [(key: String, change: SettingsFile.Change)] in
            let path = place == .mac ? \AppSettings.confirmLevels : \.farConfirmLevels
            return new.compactMap { kind, level in
                let old = settings[keyPath: path][kind] ?? .ask
                guard old != level else { return nil }
                return ("confirm.\(kind.rawValue).\(place.rawValue)", SettingsFile.Change(title: "\(kind.title), \(place == .mac ? "at your Mac" : "on your phone or away")", old: old.title, new: level.title) {
                    settings[keyPath: path][kind] = level
                    return { settings[keyPath: path][kind] = old }
                })
            }
        }
    }

    /// What Claude wrote, the way the setting keeps it: "+0.25" is counted from what it is now, and a voice goes by its name.
    private static func value(_ wish: Any, for item: SettingsFile.Item, now: Any) -> Any {
        if let number = wish as? Int, !(wish is Bool), now is Double { return Double(number) }
        guard let text = (wish as? String)?.trimmingCharacters(in: .whitespaces) else { return wish }
        if let now = now as? Double, let number = Double(text) {
            guard text.hasPrefix("+") || text.hasPrefix("-") else { return number }
            let range = item.key == "speechSpeed" ? Tempo.range : 0...1
            return min(max(now + number, range.lowerBound), range.upperBound)
        }
        if now is Bool, let isOn = ["true": true, "on": true, "false": false, "off": false][text.lowercased()] { return isOn }
        if let voices = names(for: item.key) {
            func match(_ fits: (String) -> Bool) -> String? { voices.first { fits($0.name.lowercased()) }?.id }
            return match { $0 == text.lowercased() } ?? match { $0.hasPrefix(text.lowercased() + " ") } ?? wish
        }
        if item.key == "barPosition" { return text.lowercased() }
        if ["actionSpeed", "model"].contains(item.key) { return text.capitalized }
        return text
    }

    private static func names(for key: String) -> [(id: String, name: String)]? {
        switch key {
        case "voice": NaturalVoice.voices.map { ($0.id, $0.name) } + Speaker.voices().map { ($0.identifier, Speaker.label($0)) }
        case "mandarinVoice": NaturalVoice.mandarinVoices.map { ($0.id, $0.name) } + ChineseVoice.voices().map { ($0.identifier, ChineseVoice.label($0)) }
        default: nil
        }
    }

    private static func list() -> String {
        items.map { item in
            let now = item.get(AppSettings.shared)
            guard let voices = names(for: item.key) else { return "\(item.key) (\(item.title)): \(now is Bool ? (now as? Bool == true ? "true" : "false") : "\(now)")" }
            let id = now as? String ?? "", name = voices.first { id.isEmpty || $0.id == id }?.name ?? id
            return "\(item.key) (\(item.title)): \(name). There are: \(voices.map(\.name).joined(separator: ", "))"
        }.joined(separator: "\n") + "\nconfirmations, at the Mac: " + open.map { "\($0.rawValue) \((AppSettings.shared.confirmLevels[$0] ?? .ask).rawValue)" }.joined(separator: ", ")
            + "; on the phone or away: " + open.map { "\($0.rawValue) \((AppSettings.shared.farConfirmLevels[$0] ?? .ask).rawValue)" }.joined(separator: ", ")
    }

    // MARK: The question

    static func question(_ changes: [(key: String, change: SettingsFile.Change)], inChinese: Bool) -> String {
        let parts = changes.map { key, change in
            inChinese ? "“\(titles[key] ?? kindTitle(key) ?? change.title)”从\(chinese(change.old))改成\(chinese(change.new))" : "“\(change.title)” from \(change.old) to \(change.new)"
        }
        return inChinese ? "要把\(parts.joined(separator: "，"))吗？" : "Change \(parts.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))))?"
    }

    private static let titles = ["shortcut": "快捷键", "model": "模型", "actionSpeed": "操作速度", "mouseSpeed": "鼠标速度", "sendVoiceWhenIPause": "停顿后自动发送", "listeningSounds": "聆听提示音",
                                 "name": "唤醒名字", "sayHiBack": "打招呼和道别", "readRepliesAloud": "朗读回复", "voice": "声音", "mandarinVoice": "普通话声音", "speechSpeed": "说话速度",
                                 "understandChinese": "听懂中文", "barPosition": "悬浮条位置", "language": "界面语言"]
    private static func kindTitle(_ key: String) -> String? {
        let parts = key.split(separator: ".").map(String.init)
        guard parts.count == 3, let what = ["sending": "发送", "closing": "关闭未保存的内容", "agents": "启动编程助手", "shortcuts": "开始快捷任务"][parts[1]] else { return nil }
        return what + (parts[2] == "mac" ? "前的确认（在 Mac 上）" : "前的确认（用手机或离开时）")
    }
    private static func chinese(_ value: String) -> String {
        ["Don't ask": "不询问", "Countdown": "倒计时", "Ask me": "先询问", "On": "开", "Off": "关", "Left": "左边", "Center": "中间", "Right": "右边", "Default": "默认", "Smartest": "最聪明", "Deliberate": "慢", "Balanced": "适中", "Fast": "快"][value] ?? " \(value) "
    }
}
