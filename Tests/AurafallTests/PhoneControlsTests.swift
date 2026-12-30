import Foundation
import Testing
@testable import Aurafall

private typealias JSON = [String: Any]

/// Everything on the pages, flat.
@MainActor private struct Shown {
    let json: JSON
    init(_ controls: PhoneControls, _ language: Language = .en) { json = controls.pages(in: language).json }
    var pages: [JSON] { json["pages"] as? [JSON] ?? [] }
    func rows(_ page: String? = nil) -> [JSON] { pages.filter { page == nil || $0["id"] as? String == page }.flatMap { $0["sections"] as? [JSON] ?? [] }.flatMap { $0["rows"] as? [JSON] ?? [] } }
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
            (settings.speakReplies, settings.speechSpeed, settings.mouseSpeed, settings.wakeByName, settings.wakeName) = (false, 1.5, 0.85, true, "")
            (settings.quietHours, settings.quietFrom, settings.quietTo) = (true, 1290, 480)
            (settings.providerRaw, settings.mustChooseAI, settings.speedTierRaw, settings.awakeMinutes) = (Provider.claude.rawValue, false, SpeedTier.smartest.rawValue, 60)
            settings.watchChats = true
            settings.watchedChatApps = [.orca]
            let shown = Shown(controls)
            #expect(shown.value("Read replies aloud") == "Off" && shown.value("Speed") == "1.5×" && shown.value("Mouse speed") == "85%" && shown.value("Name") == WakeName.standard)
            #expect(shown.value("From") == "21:30" && shown.value("To") == "8:00" && shown.value("Model") == "Smartest (\(SpeedTier.smartest.model))" && shown.value("For") == "1 hour")
            #expect(shown.value(ChatApp.orca.name) == "On" && shown.value(ChatApp.claude.name) == "Off")
            settings.wakeByName = false
            #expect(Shown(controls).value("Name") == nil)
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

    /// Nothing on these pages can be pressed yet, and neither language misses a text.
    @MainActor @Test func thePagesAreOnlyToLookAt() async throws {
        try await withControls { controls in
            AppSettings.shared.quietHours = true
            for language in [Language.en, .zh] {
                let shown = Shown(controls, language)
                #expect(JSONSerialization.isValidJSONObject(shown.json) && shown.pages.count == 7 && Set(shown.pages.map { $0["id"] as? String }).count == 7)
                let known = ["info", "note", "item"], odd = shown.rows().filter { !known.contains($0["type"] as? String ?? "") || $0["actions"] != nil || $0["key"] != nil }
                #expect(odd.isEmpty)
                #expect(shown.rows("safety").count >= ConfirmKind.allCases.count + 5)
                // Used by the pretend Mac of the phone app, to look at.
                if let folder = ProcessInfo.processInfo.environment["AURAFALL_PAGES"] { try JSONSerialization.data(withJSONObject: shown.json).write(to: URL(fileURLWithPath: folder).appendingPathComponent("settings-\(language.rawValue).json")) }
            }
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
        let scene = try await PhoneScene(), settings = AppSettings.shared
        defer { settings.listeningSounds = true; scene.end() }
        let phone = try scene.pair("Phone", platform: "android")
        #expect(try await scene.ask("GET", "/v1/settings").status == 401)
        #expect(try await scene.ask("POST", "/v1/settings", phone.token).status == 405)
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
    }
}
