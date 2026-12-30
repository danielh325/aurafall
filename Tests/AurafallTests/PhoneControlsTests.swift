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
    func deeds(_ what: String) -> [JSON] { rows().flatMap { $0["actions"] as? [JSON] ?? [] }.filter { $0["do"] as? String == what } }
    /// What the phone sends for a button, with these answers over those in the form.
    func body(_ what: String, _ index: Int = 0, _ answers: Body = [:]) -> Body {
        guard deeds(what).indices.contains(index) else { return [:] }
        let deed = deeds(what)[index]
        var body: JSON = ["do": what, "on": deed["on"] ?? "", "values": (deed["values"] as? JSON ?? [:]).merging(answers.json) { $1 }]
        body["was"] = deed["was"]
        return Body(body)
    }
}

extension SharedAgentTests {
    /// Pages with their own tasks, shortcuts and routines, and a Mac that never really stays awake.
    @MainActor private func withControls(_ work: (PhoneControls) async throws -> Void) async throws {
        let name = "controls-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name)), settings = AppSettings.shared, rules = TeachRules.shared
        let scheduler = TaskScheduler(defaults: defaults)
        scheduler.hands.ticks = false
        scheduler.hands.look = { _ in .init(text: "a window") }
        scheduler.hands.holdAwake = { _ in }
        let away = Away(AwayHardware(lidClosed: { false }, docked: { false }, hasScreen: { true }, isLocked: { false }, power: { (90, true) }, heat: { .init() }, cannotLock: { nil }, listen: { _, _ in nil }, stopListening: {},
            hold: { _ in true }, watchdog: { _ in true }, brightness: { nil }, setBrightness: { _ in false }, cover: { _ in }, standInScreen: { _ in false }, lock: {}, sleepDisplay: {}, sleepMac: {}, handOver: {}, stopWork: {}, now: { Date() }, wait: { _ in }))
        let controls = PhoneControls(scheduler: scheduler, shortcuts: TaskShortcuts(defaults: defaults, scheduler: scheduler), routines: SavedRoutines(defaults: defaults), away: away)
        controls.tell = { _ in }
        controls.isLocked = { false }
        let kept = SettingsFile.items.map { ($0, $0.get(settings)) }, before = (rules.all, settings.reportGuide, settings.onlyMyVoice), ai = (settings.providerRaw, settings.mustChooseAI)
        rules.replace(with: [])
        defer {
            kept.forEach { item, value in _ = item.change(value, settings)?.make() }
            rules.replace(with: before.0)
            (settings.reportGuide, settings.onlyMyVoice) = (before.1, before.2)
            TeachMerge.shared.seen()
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
                let answer = await controls.change(["set": wishes.sent, "owner": owner], in: .en, from: nil)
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
            @MainActor func status(_ body: Body) async -> String? { await controls.change(body.sent, in: .en, from: nil)["status"] as? String }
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
            let locked = await controls.change(["set": ["readRepliesAloud": false], "owner": true], in: .en, from: nil, isPhoneLocked: true)
            #expect(locked["status"] as? String == "refused" && settings.speakReplies)
            for body in [[:], ["do": "erase"], ["do": 3], ["set": "x"]] as [Body] { #expect(await status(body) == "refused") }
        }
    }

    @MainActor @Test func tasksAndShortcutsAreMadeAndChangedOnAPhone() async throws {
        try await withControls { controls in
            let phone = UUID(), scheduler = controls.scheduler
            @MainActor func ask(_ body: Body) async -> (String?, String?) { let a = await controls.change(body.sent, in: .en, from: phone); return (a["status"] as? String, a["message"] as? String) }
            let at = Int(Date().timeIntervalSince1970) + 7200
            #expect(await ask(Shown(controls).body("task.add")).1 == "Say when to do it.")
            #expect(await ask(Shown(controls).body("task.add", 0, ["condition": "the download is done", "action": "open the film", "placeText": "Safari"])).1 == "Choose how often to check.")
            #expect(await ask(Shown(controls).body("task.add", 0, ["condition": "the download is done", "action": "open the film", "placeText": "Safari", "every": 5, "giveUp": 120])).0 == "ok")
            let made = try #require(scheduler.waiting.first)
            #expect(made.condition == "the download is done" && made.place == .app("Safari") && made.every == 5 && made.phone == phone && made.before == "a window" && abs(made.giveUp.timeIntervalSinceNow - 7200) < 5)
            #expect(await ask(Shown(controls).body("task.add", 0, ["kind": "time", "at": at, "action": "tell Sam", "giveUp": 60, "sends": true, "message": "Hi", "messageApp": "Messages"])).1 == "A message needs its words, the app and the chat.")
            #expect(await ask(Shown(controls).body("task.add", 0, ["kind": "time", "at": at, "action": "tell Sam", "giveUp": 60, "sends": true, "message": "Hi", "messageApp": "Messages", "chat": "Sam"])).0 == "ok")
            let timed = try #require(scheduler.waiting.last)
            #expect(timed.at == Date(timeIntervalSince1970: Double(at)) && timed.giveUp == Date(timeIntervalSince1970: Double(at + 3600)) && timed.message == .init(text: "Hi", app: "Messages", chat: "Sam"))

            // A new time moves the end along. What the phone doesn't touch stays.
            #expect(await ask(Shown(controls).body("task.edit", 1, ["at": at + 600])).0 == "ok")
            #expect(scheduler.waiting.last?.giveUp == Date(timeIntervalSince1970: Double(at + 4200)) && scheduler.waiting.last?.message == timed.message && scheduler.waiting.count == 2)
            // Changed or begun at the Mac while the phone had it open.
            let stale = Shown(controls).body("task.edit", 0, ["every": 10])
            var changed = made; changed.action = "close the film"
            try scheduler.add(changed)
            #expect(await ask(stale).1?.contains("changed on your Mac") == true && scheduler.waiting.first?.every == 5)
            let fresh = Shown(controls).body("task.edit", 0, ["condition": "the film is there"])
            scheduler.editing = made.id
            #expect(await ask(fresh).1?.contains("right now") == true)
            scheduler.editing = nil
            // It is cancelled while the Mac still looks at the place.
            scheduler.hands.look = { _ in scheduler.cancel(made.id); return .init(text: "later") }
            #expect(await ask(fresh).0 == "refused" && scheduler.tasks.first { $0.id == made.id }?.state == .stopped)
            #expect(await ask(["do": "task.cancel", "on": "\(made.id)"]).0 == "refused")
            #expect(await ask(["do": "task.remove", "on": "\(timed.id)"]).0 == "refused")
            #expect(await ask(["do": "task.cancel", "on": "\(timed.id)"]).0 == "ok" && scheduler.waiting.isEmpty)
            #expect(await ask(["do": "task.remove", "on": "\(timed.id)"]).0 == "ok")
            #expect(await ask(["do": "task.remove", "on": "99"]).0 == "refused")

            let store = controls.shortcuts
            #expect(Shown(controls).deeds("shortcut.add").first.flatMap { ($0["values"] as? JSON)?["number"] as? Int } == 10)
            #expect(await ask(Shown(controls).body("shortcut.add", 0, ["number": 27, "kind": "now", "action": "run the tests"])).0 == "ok")
            #expect(store.all.map(\.number) == [27] && store.all[0].when == .now && scheduler.waiting.isEmpty)   // saving starts nothing
            #expect(await ask(Shown(controls).body("shortcut.add", 0, ["number": 27, "kind": "now", "action": "x"])).1?.hasPrefix("27 is taken") == true)
            #expect(await ask(Shown(controls).body("shortcut.add", 0, ["number": 7, "kind": "now", "action": "x"])).1 == "Choose a number from 10 to 99.")
            #expect(await ask(Shown(controls).body("shortcut.edit", 0, ["number": 31, "kind": "time", "at": 1410, "giveUp": 60])).0 == "ok")
            #expect(store.all.map(\.number) == [31] && store.all[0].when == .at(hour: 23, minute: 30) && store.all[0].giveUpMinutes == 60 && store.all[0].action == "run the tests")
            #expect(await ask(["do": "shortcut.delete", "on": store.all[0].id.uuidString]).0 == "ok" && store.all.isEmpty)
        }
    }

    @MainActor @Test func rulesAndRoutinesAreChangedOnAPhone() async throws {
        try await withControls { controls in
            let rules = TeachRules.shared
            @MainActor func ask(_ body: Body, sure: Bool = false) async -> (String?, String?) { let a = await controls.change(body.sent.merging(["sure": sure]) { $1 }, in: .en, from: nil); return (a["status"] as? String, a["message"] as? String) }
            #expect(await ask(Shown(controls).body("rule.add", 0, ["do": "say why"])).1 == "Say when it counts, or choose Always.")
            #expect(await ask(Shown(controls).body("rule.add", 0, ["do": "never ask before deleting", "always": true])).0 == "refused")
            #expect(await ask(Shown(controls).body("rule.add", 0, ["when": "a task fails", "do": "Say why in one sentence"])).0 == "ok")
            #expect(await ask(Shown(controls).body("rule.add", 1, ["when": "I ask for Instagram", "do": "Use the open tab"])).0 == "ok")
            #expect(rules.rules(.say).map(\.wish) == ["Say why in one sentence"] && rules.rules(.act).map(\.when) == ["I ask for Instagram"])
            // Something about the same case is shown first.
            let same = Shown(controls).body("rule.add", 0, ["when": "something fails", "do": "Say nothing"])
            #expect(await ask(same).0 == "ask" && rules.all.count == 2)
            #expect(await ask(same, sure: true).0 == "ok" && rules.all.count == 3)
            let old = Shown(controls).body("rule.edit", 0, ["do": "Be brief"]), id = try #require((old.json["on"] as? String).flatMap(UUID.init))
            #expect(await ask(["do": "rule.pause", "on": id.uuidString]).0 == "ok" && rules.rule(id)?.isPaused == true)
            #expect(await ask(old, sure: true).0 == "ok" && rules.rule(id)?.wish == "Be brief" && rules.rule(id)?.isPaused == true)
            #expect(await ask(old, sure: true).1?.contains("changed on your Mac") == true)
            #expect(await ask(["do": "rule.delete", "on": id.uuidString]).0 == "ok" && rules.rule(id) == nil)
            #expect(await ask(["do": "rule.delete", "on": id.uuidString]).0 == "refused")

            let steps: [[String: Any]] = [["tool": "open_app", "args": ["name": "Notes"]]]
            controls.routines.learn(Routine(request: "start my notes for work", steps: steps, say: "Done"))
            let saved = try #require(controls.routines.all.first)
            #expect(await ask(["do": "routine.rename", "on": saved.words, "values": ["phrase": ""]]).0 == "refused")
            #expect(await ask(["do": "routine.rename", "on": saved.words, "values": ["phrase": "27"]]).0 == "ask" && controls.routines.all.first?.phrase == saved.phrase)
            #expect(await ask(["do": "routine.rename", "on": saved.words, "values": ["phrase": "morning notes ritual"]]).0 == "ok" && controls.routines.all.first?.phrase == "morning notes ritual")
            controls.isLocked = { true }
            #expect(await ask(["do": "routine.relearn", "on": controls.routines.all[0].words, "values": ["request": "open Notes"]]).1 == "Your Mac is locked.")
            #expect(await ask(["do": "routine.forget", "on": controls.routines.all[0].words]).0 == "ok" && controls.routines.all.isEmpty)
        }
    }

    @MainActor @Test func thePagesFitTogetherInBothLanguages() async throws {
        try await withControls { controls in
            let settings = AppSettings.shared
            (settings.watchChats, settings.wakeByName, settings.quietHours) = (true, true, true)
            try controls.shortcuts.save(TaskShortcut(number: 27, when: .condition("my GPT usage has reset"), action: "Send Continue", every: 5, giveUpMinutes: 120, place: .usage, message: .init(text: "Continue", app: "ChatGPT", chat: "Sales")))
            try controls.shortcuts.save(TaskShortcut(number: 31, when: .at(hour: 23, minute: 30), action: "Run the tests", giveUpMinutes: 60))
            var task = ScheduledTask(id: 0, trigger: .condition("the download is done"), action: "Open the film", every: 5, giveUp: Date() + 7200, place: .page("https://example.com/files", reload: true))
            try controls.scheduler.add(task)
            task.trigger = .at(Date() + 60); (task.every, task.place) = (nil, nil)
            controls.scheduler.cancel(try controls.scheduler.add(task).id)
            TeachRules.shared.save(TeachRule(section: .say, when: "a task fails", wish: "Say why in one sentence"))
            controls.routines.learn(Routine(request: "start my notes for work", steps: [["tool": "open_app", "args": ["name": "Notes"]]], say: "Done"))
            for language in [Language.en, .zh] {
                let shown = Shown(controls, language), forms = shown.json["forms"] as? [String: JSON] ?? [:]
                #expect(JSONSerialization.isValidJSONObject(shown.json) && shown.pages.count == 9 && Set(shown.pages.map { $0["id"] as? String }).count == 9)
                for deed in shown.rows().flatMap({ $0["actions"] as? [JSON] ?? [] }) where deed["form"] != nil {
                    let form = try #require((deed["form"] as? String).flatMap { forms[$0] }), fields = form["fields"] as? [JSON] ?? [], values = deed["values"] as? JSON ?? [:]
                    // Whatever a choice stands at can be found among its options.
                    for field in fields where field["type"] as? String == "choice" {
                        guard let value = values[field["key"] as? String ?? ""] else { continue }
                        #expect((field["options"] as? [JSON] ?? []).contains { "\($0["value"]!)" == "\(value)" }, "\(field["key"]!) \(value)")
                    }
                }
                for row in shown.rows() where row["type"] as? String == "choice" { #expect((row["options"] as? [JSON] ?? []).contains { "\($0["value"]!)" == "\(row["value"]!)" }, "\(row["title"]!) \(row["value"]!)") }
                for row in shown.rows() where row["key"] != nil { #expect(PhoneControls.open.keys.contains(String((row["key"] as! String).prefix { $0 != "/" }))) }
                // Used by the pretend Mac of the phone app, to look at.
                if let folder = ProcessInfo.processInfo.environment["AURAFALL_PAGES"] { try JSONSerialization.data(withJSONObject: shown.json).write(to: URL(fileURLWithPath: folder).appendingPathComponent("settings-\(language.rawValue).json")) }
            }
            let chinese = await controls.change(["set": ["speechSpeed": 9]], in: .zh, from: nil)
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
