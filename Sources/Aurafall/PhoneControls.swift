import CryptoKit
import Foundation

/// Settings on a phone. The Mac describes the pages and the phone only draws them, so what is added here needs no new app there.
/// The Mac's settings are the only ones there are: the phone shows them and asks for changes, which go by the same rules as here.
///
/// What a phone can change with a tap, what takes its fingerprint or PIN first, and what it only shows, is decided in this file. What isn't in it can't be changed from a phone:
/// confirmations, whose voice counts, unlocking, keys, permissions and phones.
@MainActor
final class PhoneControls {
    static let shared = PhoneControls()
    typealias JSON = [String: Any]

    /// When a change takes the phone's fingerprint or PIN, as someone else may be holding it.
    enum Check: String { case on, always }

    /// What came of a change.
    enum Outcome {
        /// Done, perhaps with something to say about it.
        case done(String? = nil)
        case refused(String)
        /// Done only once the user has said yes to this as well.
        case ask(String)
        /// Done only once the phone knows its owner is there.
        case needsOwner
    }

    var tell: (Set<SettingsFile.Effect>) -> Void = SettingsImport.apply   // tests must not take the user's shortcut

    let scheduler: TaskScheduler, shortcuts: TaskShortcuts, away: Away
    var settings: AppSettings { .shared }

    init(scheduler: TaskScheduler? = nil, shortcuts: TaskShortcuts? = nil, away: Away? = nil) {
        (self.scheduler, self.shortcuts, self.away) = (scheduler ?? .shared, shortcuts ?? .shared, away ?? .shared)
    }

    // MARK: Asking and changing

    private var seq = Int(Date().timeIntervalSince1970 * 1000)   // keeps rising when the app is opened again
    nonisolated static let waits: TimeInterval = 20
    private static let looksEvery: Duration = .milliseconds(500)

    /// What was sent last in each language, and its tag.
    private var last: [Language: (stamp: String, tag: String)] = [:]

    /// All pages, and a tag that is the same as long as they are. Something changed and changed back gets a new one: a phone may have seen what was in between.
    func pages(in language: Language) -> (json: JSON, tag: String) {
        let json: JSON = ["pages": all(Words(isChinese: language.isChinese)), "forms": JSON()], stamp = Self.stamp(json)
        seq += 1
        let tag = last[language].flatMap { $0.stamp == stamp ? $0.tag : nil } ?? "\(stamp)-\(seq)"
        last[language] = (stamp, tag)
        return (json.merging(["seq": seq, "tag": tag]) { $1 }, tag)
    }

    /// The pages once they differ from those the phone has; nil if nothing changes for a while.
    func next(after tag: String?, in language: Language, for time: TimeInterval = PhoneControls.waits, isGone: () -> Bool = { false }) async -> JSON? {
        let end = Date() + time
        while true {
            let now = pages(in: language)
            if now.tag != tag { return now.json }
            guard Date() < end, !isGone(), !Task.isCancelled else { return nil }
            try? await Task.sleep(for: Self.looksEvery)
        }
    }

    /// `body`: `{"set": {key: value}}` or `{"do": …}`, with `"owner": true` once the phone has checked, and `"sure": true` after a yes to what it was asked.
    func change(_ body: JSON, in language: Language, isPhoneLocked: Bool = false) async -> JSON {
        let words = Words(isChinese: language.isChinese), outcome: Outcome
        do {
            if isPhoneLocked { throw ToolError.failed("Unlock your phone first.") }
            let hasOwner = body["owner"] as? Bool == true
            if let wishes = body["set"] as? JSON { outcome = try set(wishes, hasOwner: hasOwner) }
            else if let what = body["do"] as? String {
                outcome = try await act(what, isSure: body["sure"] as? Bool == true, hasOwner: hasOwner, words)
            } else { throw ToolError.failed("That request isn't complete.") }
        } catch { outcome = .refused((error as? ToolError)?.message ?? error.localizedDescription) }
        var answer: JSON = switch outcome {
        case .done(let text): ["status": "ok", "message": text ?? NSNull()]
        case .refused(let why): ["status": "refused", "message": words.own(why)]
        case .ask(let question): ["status": "ask", "message": question]
        case .needsOwner: ["status": "owner"]
        }
        answer["page"] = pages(in: language).json
        return answer
    }

    /// Settings with a value. Checks all of them before it changes any.
    private func set(_ wishes: JSON, hasOwner: Bool) throws -> Outcome {
        var changes: [SettingsFile.Change] = [], needsOwner = false
        for (key, wish) in wishes.sorted(by: { $0.key < $1.key }) {
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init), name = parts.first ?? ""
            guard let check = Self.open[name], let item = SettingsFile.items.first(where: { $0.key == name }) else { throw ToolError.failed("That can only be changed on your Mac.") }
            var new = wish
            if name == "chatAlertApps" {   // one switch for each app
                guard parts.count == 2, let app = ChatApp(rawValue: parts[1]), let isOn = wish as? Bool else { throw ToolError.failed("That isn't a possible value.") }
                new = ChatApp.allCases.filter { $0 == app ? isOn : settings.watchedChatApps.contains($0) }.map(\.rawValue)
            } else if parts.count > 1 { throw ToolError.failed("That isn't a possible value.") }
            if name == "model", settings.provider != .claude || settings.mustChooseAI { throw ToolError.failed("That can only be changed on your Mac.") }
            if Self.fixedWhileAwake.contains(name), away.isOn { throw ToolError.failed("Stop Stay awake first.") }
            guard let change = item.change(new, settings) else { throw ToolError.failed("That isn't a possible value.") }
            if check == .always || check == .on && new as? Bool == true { needsOwner = true }
            if change.old != change.new { changes.append(change) }
        }
        if needsOwner, !hasOwner { return .needsOwner }
        changes.forEach { _ = $0.make() }
        tell(Set(changes.compactMap(\.effect)))
        return .done()
    }

    /// The settings a phone may change, and which of them take a check first. Nil: none.
    static let open: [String: Check?] = [
        "actionSpeed": nil, "mouseSpeed": nil, "model": nil,
        "readRepliesAloud": nil, "voice": nil, "mandarinVoice": nil, "speechSpeed": nil, "understandChinese": nil,
        "sendVoiceWhenIPause": nil, "listeningSounds": nil, "name": nil, "sayHiBack": nil, "listenForName": .on,
        "quietHours": nil, "quietFrom": nil, "quietTo": nil, "chatAlerts": nil, "chatAlertApps": nil, "usageAlerts": nil,
        "awakeMinutes": .always, "awakeWithLidClosed": .always, "awakeBlackScreen": .always, "awakeBattery": .always,
    ]
    private static let fixedWhileAwake: Set = ["awakeMinutes", "awakeWithLidClosed", "awakeBlackScreen"]

    // MARK: What the buttons do

    private func act(_ what: String, isSure: Bool, hasOwner: Bool, _ t: Words) async throws -> Outcome {
        let gone = ToolError.failed("That isn't there any more.")
        switch what {
        case "awake.start", "awake.more":
            guard hasOwner else { return .needsOwner }
            guard !AwayCheck.shared.isRunning else { throw ToolError.failed("The test with the lid closed is running on your Mac.") }
            if what == "awake.more" { guard away.isOn else { throw gone }; away.extend(minutes: 30) } else { try away.start(.chosen) }
            return .done()
        case "awake.stop":
            guard away.isOn else { throw gone }
            if away.phase == .gone, !isSure { return .ask(t("Your Mac locks then, and \(AppName.current) can't use its apps until someone signs in. Stop?", "之后 Mac 会锁定，在有人登录之前，\(AppName.current) 无法使用其中的应用。要停止吗？")) }
            away.end()
            return .done()
        default: throw ToolError.failed("That can only be changed on your Mac.")
        }
    }

    // MARK: Small things

    /// The same for the same content, whenever it is made.
    static func stamp(_ json: JSON) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else { return "" }
        return SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Texts in the phone's language.
    struct Words {
        let isChinese: Bool
        func callAsFunction(_ english: String, _ chinese: String) -> String { isChinese ? chinese : english }
        func time(_ minutes: Int) -> String { StayAwakeRequest.spoken(minutes, inChinese: isChinese) }
        func clock(_ date: Date) -> String { ScheduledTask.clock(date, inChinese: isChinese) }
        /// What the Mac says itself, such as why something can't be saved.
        func own(_ english: String) -> String {
            guard isChinese else { return english }
            return Self.known[english] ?? Language.zh.own(english)
        }

        private static let known = [
            "Unlock your phone first.": "请先解锁手机。",
            "That request isn't complete.": "请求不完整。",
            "That can only be changed on your Mac.": "这一项只能在 Mac 上修改。",
            "That isn't a possible value.": "不能设为这个值。",
            "Stop Stay awake first.": "请先停止保持唤醒。",
            "That isn't there any more.": "它已经不在了。",
            "The test with the lid closed is running on your Mac.": "Mac 正在进行合盖测试。",
        ]
    }
}
