import Foundation
import Testing
@testable import Aurafall

private typealias JSON = [String: Any]

/// What a phone sends. Only ever used on the main thread.
private struct Body: @unchecked Sendable, ExpressibleByDictionaryLiteral {
    var json: JSON
    init(_ json: JSON) { self.json = json }
    /// As it arrives: numbers in JSON are neither Int nor Double yet.
    var sent: JSON { (try? JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: json))) as? JSON ?? [:] }
    init(dictionaryLiteral pairs: (String, Any)...) { json = JSON(uniqueKeysWithValues: pairs) }
}

/// Everything on the pages, flat.
@MainActor private struct Shown {
    let json: JSON
    init(_ controls: PhoneControls, _ language: Language = .en) { json = controls.pages(in: language).json }
    var pages: [JSON] { json["pages"] as? [JSON] ?? [] }
    func rows(_ page: String? = nil) -> [JSON] { pages.filter { page == nil || $0["id"] as? String == page }.flatMap { $0["sections"] as? [JSON] ?? [] }.flatMap { $0["rows"] as? [JSON] ?? [] } }
    func setting(_ key: String) -> JSON? { rows().first { $0["key"] as? String == key } }
    func value(_ title: String) -> String? { rows().first { $0["title"] as? String == title }?["value"] as? String }
}

extension SharedAgentTests {
    /// Pages with their own tasks and shortcuts, and a Mac that never really stays awake.
    @MainActor private func withControls(_ work: (PhoneControls) async throws -> Void) async throws {
        let name = "controls-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name)), settings = AppSettings.shared
        let scheduler = TaskScheduler(defaults: defaults)
        scheduler.hands.ticks = false
        scheduler.hands.holdAwake = { _ in }
        let away = Away(AwayHardware(lidClosed: { false }, docked: { false }, hasScreen: { true }, isLocked: { false }, power: { (90, true) }, heat: { .init() }, cannotLock: { nil }, listen: { _, _ in nil }, stopListening: {},
            hold: { _ in true }, watchdog: { _ in true }, brightness: { nil }, setBrightness: { _ in false }, cover: { _ in }, standInScreen: { _ in false }, lock: {}, sleepDisplay: {}, sleepMac: {}, handOver: {}, stopWork: {}, now: { Date() }, wait: { _ in }))
        let controls = PhoneControls(scheduler: scheduler, shortcuts: TaskShortcuts(defaults: defaults, scheduler: scheduler), away: away)
        controls.tell = { _ in }
        let kept = SettingsFile.items.map { ($0, $0.get(settings)) }, ai = (settings.providerRaw, settings.mustChooseAI)
        defer {
            kept.forEach { item, value in _ = item.change(value, settings)?.make() }
            (settings.providerRaw, settings.mustChooseAI) = ai
            defaults.removePersistentDomain(forName: name)
        }
        try await work(controls)
    }

    @MainActor @Test func aPhoneSeesTheSettingsAsTheyAre() async throws {
        try await withControls { controls in
            let settings = AppSettings.shared
            (settings.speakReplies, settings.speechSpeed, settings.wakeByName, settings.quietHours, settings.quietFrom) = (false, 1.5, true, true, 1290)
            settings.watchChats = true
            settings.watchedChatApps = [.orca]
            let shown = Shown(controls)
            #expect(shown.setting("readRepliesAloud")?["value"] as? Bool == false && shown.setting("speechSpeed")?["value"] as? Double == 1.5 && shown.setting("speechSpeed")?["enabled"] as? Bool == false)
            #expect(shown.setting("quietFrom")?["value"] as? Int == 1290 && shown.setting("chatAlertApps/orca")?["value"] as? Bool == true && shown.setting("chatAlertApps/claude")?["value"] as? Bool == false)
            #expect(shown.setting("listenForName")?["owner"] as? String == "on" && shown.setting("awakeMinutes")?["owner"] as? String == "always" && shown.setting("name") != nil)
            settings.wakeByName = false
            #expect(Shown(controls).setting("name") == nil)
        }
    }

    @MainActor @Test func aPhoneChangesSettingsWithTheMacsOwnRules() async throws {
        try await withControls { controls in
            let settings = AppSettings.shared
            var told: Set<SettingsFile.Effect> = []
            controls.tell = { told.formUnion($0) }
            @MainActor func set(_ wishes: Body, owner: Bool = false) async -> (String?, String?) {
                let answer = await controls.change(["set": wishes.sent, "owner": owner], in: .en)
                return (answer["status"] as? String, answer["message"] as? String)
            }
            (settings.speakReplies, settings.speechSpeed, settings.quietHours, settings.wakeByName, settings.providerRaw) = (true, 1, true, false, Provider.claude.rawValue)
            settings.mustChooseAI = false
            #expect(await set(["readRepliesAloud": false]).0 == "ok" && !settings.speakReplies && told == [.voice])
            #expect(await set(["speechSpeed": 1.5]).0 == "ok" && settings.speechSpeed == 1.5)
            #expect(await set(["quietFrom": 1290, "quietTo": 480]).0 == "ok" && settings.quietFrom == 1290 && settings.quietTo == 480)
            #expect(await set(["model": "Smartest"]).0 == "ok" && settings.speedTier == .smartest)
            settings.watchedChatApps = [.claude]
            #expect(await set(["chatAlertApps/orca": true]).0 == "ok" && settings.watchedChatApps == [.claude, .orca])
            #expect(await set(["chatAlertApps/claude": false]).0 == "ok" && settings.watchedChatApps == [.orca])

            // What can't be is refused, and then nothing of it counts.
            for wrong in [["speechSpeed": 9], ["speechSpeed": true], ["quietFrom": 5000], ["voice": "nobody"], ["model": "Cheapest"], ["readRepliesAloud": "yes"], ["chatAlertApps/nothing": true], ["chatAlertApps": ["claude"]], ["readRepliesAloud/x": true]] as [Body] {
                #expect(await set(wrong).0 == "refused", "\(wrong)")
            }
            #expect(await set(["readRepliesAloud": true, "speechSpeed": 9]).0 == "refused" && !settings.speakReplies)
            settings.providerRaw = Provider.deepseek.rawValue
            #expect(await set(["model": "Default"]).0 == "refused")
        }
    }

    /// Whoever picks up an unlocked phone can't loosen what guards the Mac.
    @MainActor @Test func whatGuardsTheMacStaysOutOfAPhonesReach() async throws {
        try await withControls { controls in
            let settings = AppSettings.shared
            @MainActor func status(_ body: Body) async -> String? { await controls.change(body.sent, in: .en)["status"] as? String }
            settings.wakeByName = false
            // Never, not even for the owner.
            let never = ["pauseBeforeSending", "confirmations", "confirmationsAway", "shortcut", "barPosition", "replyBackground", "replyText", "keepScreenFrame", "onlyMyVoice", "alsoGuests", "provider", "serviceAddress", "phoneLink", "directLink", "memory", "claudePath"]
            for key in never { for value in [true, 2, "never", ["sending": "never"]] as [Any] { #expect(await status(["set": [key: value], "owner": true]) == "refused", "\(key)") } }
            let shown = Shown(controls)
            for key in never { #expect(shown.setting(key) == nil, "\(key)") }
            #expect(shown.rows("safety").allSatisfy { ["info", "note"].contains($0["type"] as? String) } && shown.rows("safety").count >= 12)
            #expect(shown.rows("usage").allSatisfy { $0["type"] as? String == "info" })
            // Everything new in the Mac's list has to be decided on, here and in `open`.
            #expect(Set(SettingsFile.items.map(\.key)).subtracting(PhoneControls.open.keys) == ["pauseBeforeSending", "language", "confirmations", "confirmationsAway", "shortcut", "barPosition", "replyBackground", "replyText", "keepScreenFrame", "learnFromReactions", "tryOtherLengths"])

            // Only with the owner's fingerprint or PIN: on, but not off again.
            #expect(await status(["set": ["listenForName": true]]) == "owner" && !settings.wakeByName)
            #expect(await status(["set": ["listenForName": true], "owner": true]) == "ok" && settings.wakeByName)
            #expect(await status(["set": ["listenForName": false]]) == "ok" && !settings.wakeByName)
            for (key, value) in [("awakeMinutes", 60), ("awakeWithLidClosed", true), ("awakeWithLidClosed", false), ("awakeBattery", 30)] as [(String, Any)] { #expect(await status(["set": [key: value]]) == "owner", "\(key)") }
            #expect(await status(["set": ["readRepliesAloud": false, "awakeBlackScreen": true]]) == "owner" && settings.speakReplies)
            #expect(shown.setting("listenForName")?["owner"] as? String == "on" && shown.setting("awakeMinutes")?["owner"] as? String == "always" && shown.setting("speechSpeed")?["owner"] == nil)

            #expect(await status(["do": "awake.start"]) == "owner" && !controls.away.isOn)
            settings.awakeMinutes = 60; settings.awakeWithLidClosed = false; settings.awakeBlackScreen = false
            #expect(await status(["do": "awake.start", "owner": true]) == "ok" && controls.away.isOn)
            #expect(await status(["set": ["awakeMinutes": 30], "owner": true]) == "refused")   // as on the Mac
            let end = controls.away.until
            #expect(await status(["do": "awake.more"]) == "owner" && controls.away.until == end)
            #expect(await status(["do": "awake.more", "owner": true]) == "ok" && controls.away.until > end)
            #expect(await status(["do": "awake.stop"]) == "ok" && !controls.away.isOn)

            // Nothing at all from a locked phone.
            let locked = await controls.change(["set": ["readRepliesAloud": false], "owner": true], in: .en, isPhoneLocked: true)
            #expect(locked["status"] as? String == "refused" && settings.speakReplies)
            for body in [[:], ["do": "erase"], ["do": 3], ["set": "x"]] as [Body] { #expect(await status(body) == "refused") }
        }
    }

    @MainActor @Test func aPhoneSeesTasksAndShortcuts() async throws {
        try await withControls { controls in
            let empty = Shown(controls).rows("tasks").filter { $0["type"] as? String != "note" }.count
            #expect(empty == 0)
            let later = try TaskShortcut(number: 42, when: .at(hour: 23, minute: 59), action: "Turn on Do Not Disturb", giveUpMinutes: 30).task()
            try controls.scheduler.add(try await controls.scheduler.prepared(later))
            try controls.shortcuts.save(TaskShortcut(number: 27, when: .now, action: "Run the tests"))
            let rows = Shown(controls).rows("tasks").filter { $0["type"] as? String == "item" }
            let titles = rows.compactMap { $0["title"] as? String }
            #expect(titles == ["Turn on Do Not Disturb", "27 · Run the tests"] && rows.first?["badge"] as? String == "Waiting")
        }
    }

    @MainActor @Test func thePagesFitTogetherInBothLanguages() async throws {
        try await withControls { controls in
            let settings = AppSettings.shared
            (settings.watchChats, settings.wakeByName, settings.quietHours) = (true, true, true)
            for language in [Language.en, .zh] {
                let shown = Shown(controls, language)
                #expect(JSONSerialization.isValidJSONObject(shown.json) && shown.pages.count == 7 && Set(shown.pages.map { $0["id"] as? String }).count == 7)
                // Whatever a choice stands at can be found among its options.
                for row in shown.rows() where row["type"] as? String == "choice" { #expect((row["options"] as? [JSON] ?? []).contains { "\($0["value"]!)" == "\(row["value"]!)" }, "\(row["title"]!) \(row["value"]!)") }
                for row in shown.rows() where row["key"] != nil { #expect(PhoneControls.open.keys.contains(String((row["key"] as! String).prefix { $0 != "/" }))) }
                // Used by the pretend Mac of the phone app, to look at.
                if let folder = ProcessInfo.processInfo.environment["AURAFALL_PAGES"] { try JSONSerialization.data(withJSONObject: shown.json).write(to: URL(fileURLWithPath: folder).appendingPathComponent("settings-\(language.rawValue).json")) }
            }
            let chinese = await controls.change(["set": ["speechSpeed": 9]], in: .zh)
            #expect(chinese["message"] as? String == "不能设为这个值。")
        }
    }

    @MainActor @Test func aChangeAndBackCountsAsNews() async throws {
        try await withControls { controls in
            let settings = AppSettings.shared
            settings.listeningSounds = true
            let first = controls.pages(in: .en).tag
            #expect(controls.pages(in: .en).tag == first && controls.pages(in: .zh).tag != first)
            settings.listeningSounds = false
            let second = controls.pages(in: .en).tag
            settings.listeningSounds = true
            #expect(second != first && controls.pages(in: .en).tag != first)
            #expect(await controls.next(after: controls.pages(in: .en).tag, in: .en, for: 0) == nil)
        }
    }

    @MainActor @Test func aPhoneKeepsUpWithTheSettingsOverTheRealConnection() async throws {
        let scene = try await PhoneScene(), settings = AppSettings.shared, tell = PhoneControls.shared.tell
        PhoneControls.shared.tell = { _ in }
        defer { PhoneControls.shared.tell = tell; settings.listeningSounds = true; settings.speechSpeed = 1; scene.end() }
        let phone = try scene.pair("Phone", platform: "android")
        #expect(try await scene.ask("GET", "/v1/settings").status == 401)
            #expect(try await scene.ask("POST", "/v1/settings/change", nil, ["X-Request-ID": UUID().uuidString], Data("{}".utf8)).status == 401)
        #expect(try await scene.ask("POST", "/v1/settings", phone.token).status == 405)
            #expect(try await scene.ask("GET", "/v1/settings/change", phone.token).status == 405)
        #expect(try await scene.ask("POST", "/v1/settings/change", phone.token, ["X-Aurafall": "", "X-Request-ID": UUID().uuidString], Data("{}".utf8)).status == 403)
        let first = try await scene.ask("GET", "/v1/settings", phone.token, ["X-Language": "zh"])
        #expect(first.status == 200 && (first.json["pages"] as? [JSON])?.first?["title"] as? String == "通用")
        let english = try await scene.ask("GET", "/v1/settings", phone.token, ["X-Language": "en"]), tag = try #require(english.json["tag"] as? String)

        // It waits, and hears of a change at the Mac.
        let waiting = try scene.client()
        waiting.send(scene.bytes("GET", "/v1/settings", phone.token, ["X-Language": "en", "If-None-Match": tag]))
        #expect(await waiting.read(for: 0.8).data.isEmpty)
        settings.listeningSounds = false
        let news = await waiting.answer(for: 5)
        #expect(news.status == 200 && news.json["tag"] as? String != tag && (news.json["seq"] as? Int ?? 0) > (english.json["seq"] as? Int ?? .max))

        // The same change twice counts once, and only from this phone. Nothing reaches Claude, and the conversation doesn't notice.
        @MainActor func change(_ body: Body, id: UUID = UUID(), _ more: [String: String] = [:]) async throws -> Answer {
            try await scene.ask("POST", "/v1/settings/change", phone.token, ["X-Request-ID": id.uuidString, "X-Language": "en"].merging(more) { $1 }, try JSONSerialization.data(withJSONObject: body.json))
        }
        let id = UUID(), state = scene.link.state(for: phone.id) as NSDictionary
        #expect(try await change(["set": ["speechSpeed": 1.4]], id: id).json["status"] as? String == "ok" && settings.speechSpeed == 1.4)
        settings.speechSpeed = 1
        #expect(try await change(["set": ["speechSpeed": 1.4]], id: id).json["status"] as? String == "ok" && settings.speechSpeed == 1)
        #expect(try await change(["set": ["speechSpeed": 1.4]], ["X-Phone-Locked": "1"]).json["status"] as? String == "refused" && settings.speechSpeed == 1)
        #expect(try await scene.ask("POST", "/v1/settings/change", phone.token, [:], Data("{}".utf8)).status == 400)
            #expect(try await change([:], ["X-Request-ID": "x"]).status == 400)
        #expect(scene.link.state(for: phone.id) as NSDictionary == state && scene.requests.isEmpty)

        // Changed and changed back before the Mac has looked again: whoever has seen what was in between has to hear of it.
        let before = try #require(try await scene.ask("GET", "/v1/settings", phone.token, ["X-Language": "en"]).json["tag"] as? String), still = try scene.client()
        #expect(try await scene.ask("GET", "/v1/settings", phone.token, ["X-Language": "en"]).json["tag"] as? String == before)
        still.send(scene.bytes("GET", "/v1/settings", phone.token, ["X-Language": "en", "If-None-Match": before]))
        try await Task.sleep(for: .milliseconds(100))
        let sounds = settings.listeningSounds
        _ = try await change(["set": ["listeningSounds": !sounds]])
        _ = try await change(["set": ["listeningSounds": sounds]])
        #expect(await still.answer(for: 4).status == 200)

        // Removed while it waits.
        let last = try scene.client(), now = try await scene.ask("GET", "/v1/settings", phone.token, ["X-Language": "en"]).json["tag"] as? String ?? ""
        last.send(scene.bytes("GET", "/v1/settings", phone.token, ["X-Language": "en", "If-None-Match": now]))
        try await Task.sleep(for: .milliseconds(300))
        scene.link.remove(phone.id)
        let end = await last.read(for: 5)
        #expect(end.ended && Answer(end.data).status != 200)
    }
}
