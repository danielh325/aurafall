import SwiftUI
import Testing
@testable import Aurafall

/// They use the one shared store, so they take turns with the others.
extension SharedAgentTests {
    /// Puts everything back afterwards, and never takes the real shortcut.
    @MainActor private func withCleanSettings(_ work: (AppSettings, Teaching, SettingsImport) throws -> Void) rethrows {
        let settings = AppSettings.shared, teaching = Teaching.shared, importing = SettingsImport()
        let before = (settings.shortcutRaw, settings.speedTierRaw, settings.actionSpeedRaw, settings.mouseSpeed, settings.voiceAutoSend, settings.wakeName)
        let look = (settings.speakReplies, settings.voiceID, settings.understandChinese, settings.replyBackgroundHex, settings.replyTextHex, settings.barAnchor)
        let notes = (settings.customInstructions, settings.memory)
        teaching.forgetAll()
        importing.tell = { _ in }
        defer {
            (settings.shortcutRaw, settings.speedTierRaw, settings.actionSpeedRaw, settings.mouseSpeed, settings.voiceAutoSend, settings.wakeName) = before
            (settings.speakReplies, settings.voiceID, settings.understandChinese, settings.replyBackgroundHex, settings.replyTextHex, settings.barAnchor) = look
            (settings.customInstructions, settings.memory) = notes
            _ = teaching.replace(corrections: [])
            teaching.forgetAll()
        }
        try work(settings, teaching, importing)
    }

    @MainActor private func fill(_ settings: AppSettings, _ teaching: Teaching) {
        (settings.shortcutRaw, settings.speedTierRaw, settings.actionSpeedRaw, settings.mouseSpeed, settings.voiceAutoSend, settings.wakeName) = ("⌥Space", "Smartest", "Deliberate", 0.25, false, "小雅")
        (settings.speakReplies, settings.voiceID, settings.understandChinese, settings.replyBackgroundHex, settings.replyTextHex, settings.barAnchor) = (false, NaturalVoice.voices[1].id, true, "black", "#FFCC00", "left")
        (settings.customInstructions, settings.memory) = ("Use Google Docs 👩‍💻", "- Sam is a colleague\n")
        teaching.answer(Situation.all[0], "")
        teaching.answer(Situation.all[3], "Fixed, and here is why.")
        teaching.correct("Too long", request: "Open the budget", reply: "I opened the budget.")
        (settings.reportGuide, settings.briefReplies) = ("Be brief.\nName the numbers.", "silent")
    }

    @MainActor private func empty(_ settings: AppSettings, _ teaching: Teaching) {
        (settings.shortcutRaw, settings.speedTierRaw, settings.actionSpeedRaw, settings.mouseSpeed, settings.voiceAutoSend, settings.wakeName) = ("⌃Space", "Default", "Fast", 0.85, true, "Jarvis")
        (settings.speakReplies, settings.voiceID, settings.understandChinese, settings.replyBackgroundHex, settings.replyTextHex, settings.barAnchor) = (true, "", false, "", "", "center")
        (settings.customInstructions, settings.memory) = ("", "")
        teaching.forgetAll()
    }

    @MainActor private func json(_ data: Data) throws -> [String: Any] { try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]) }
    private func file(_ parts: [String: Any], version: Any = 1) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["kind": "aurafall-settings", "version": version].merging(parts) { $1 })
    }

    @MainActor @Test func exportThenImportGivesTheSameSettingsAndUndoTakesThemBack() throws {
        try withCleanSettings { settings, teaching, importing in
            fill(settings, teaching)
            let saved = try SettingsFile.export(SettingsFile.Part.all), lessons = teaching.lessons, corrections = teaching.corrections
            empty(settings, teaching)
            let blank = try json(SettingsFile.export(SettingsFile.Part.all))["settings"] as? NSDictionary

            let found = try SettingsFile.read(saved)
            #expect(found.skipped.isEmpty && found.changes.count == 18, "\(found.changes.map(\.title)) \(found.skipped)")
            #expect(settings.shortcutRaw == "⌃Space" && teaching.lessons.isEmpty)   // looking changes nothing
            var told: [Set<SettingsFile.Effect>] = []
            importing.tell = { told.append($0) }
            try importing.make(found)
            let again = try json(SettingsFile.export(SettingsFile.Part.all)).filter { $0.key != "saved" }, first = try json(saved).filter { $0.key != "saved" }
            #expect(again as NSDictionary == first as NSDictionary)
            #expect(teaching.lessons == lessons && teaching.corrections == corrections && settings.memory == "- Sam is a colleague\n" && settings.customInstructions == "Use Google Docs 👩‍💻")
            #expect(try SettingsFile.read(saved).changes.isEmpty)

            try importing.undo?()
            let undone = try json(SettingsFile.export(SettingsFile.Part.all))["settings"] as? NSDictionary
            #expect(blank != nil && undone == blank)
            #expect(teaching.lessons.isEmpty && teaching.corrections.isEmpty && settings.memory.isEmpty && settings.customInstructions.isEmpty)
            #expect(settings.reportGuide.isEmpty && settings.briefReplies == "full" && importing.undo == nil)
            #expect(told == Array(repeating: [.shortcut, .voice, .chinese, .bar, .claude], count: 2))
        }
    }

    @MainActor @Test func aSettingsFileHoldsOnlyWhatItSays() throws {
        try withCleanSettings { settings, teaching, _ in
            fill(settings, teaching)
            let kept = (settings.serviceAddress, settings.serviceModel, settings.claudePath)
            defer { (settings.serviceAddress, settings.serviceModel, settings.claudePath) = kept }
            (settings.serviceAddress, settings.serviceModel, settings.claudePath) = ("https://secret.example", "secret-model", "/secret/claude")
            let plain = try SettingsFile.export(SettingsFile.Part.usual), text = String(decoding: plain, as: UTF8.self)
            let all = try json(plain), values = try #require(all["settings"] as? [String: Any]), withNotes = String(decoding: try SettingsFile.export(SettingsFile.Part.all), as: UTF8.self)
            #expect(Set(all.keys) == ["kind", "version", "saved", "settings", "teach", "ai"])
            #expect(Set(values.keys) == ["shortcut", "model", "actionSpeed", "mouseSpeed", "sendVoiceWhenIPause", "listeningSounds", "name", "sayHiBack", "readRepliesAloud", "voice", "mandarinVoice", "speechSpeed", "understandChinese", "replyBackground", "replyText", "language", "barPosition",
                                         "pauseBeforeSending", "confirmations", "confirmationsAway", "keepScreenFrame", "listenForName", "learnFromReactions", "tryOtherLengths", "awakeMinutes", "awakeWithLidClosed", "awakeBlackScreen", "awakeBattery", "chatAlerts", "chatAlertApps", "usageAlerts", "quietHours", "quietFrom", "quietTo"])
            for word in ["secret", "Google Docs", "Sam", "budget", "Too long"] { #expect(!text.contains(word), "\(word)") }
            #expect(!withNotes.contains("secret") && withNotes.contains("Google Docs"))
        }
        // A Mac that was never taught must not wipe what another one learned.
        try withCleanSettings { _, _, _ in
            let file = try json(SettingsFile.export(SettingsFile.Part.usual))
            #expect(file["teach"] == nil)
        }
    }

    @MainActor @Test func aBadSettingsFileChangesNothing() throws {
        let good = try SettingsFile.export(SettingsFile.Part.all)
        for data in [Data(), Data("hello".utf8), Data("[1]".utf8), Data("{}".utf8), good.dropLast(20), Data(#"{"kind":"other","version":1}"#.utf8),
                     try file([:], version: 2), try file([:], version: 0), try file([:], version: true), try file([:], version: "1"), Data(count: SettingsFile.maxBytes + 1)] {
            #expect(throws: ToolError.self) { try SettingsFile.read(Data(data)) }
        }
        #expect(throws: (any Error).self) { try SettingsFile.read(URL(fileURLWithPath: "/nowhere/settings.json")) }
    }

    @MainActor @Test func badValuesAreLeftOutAndListed() throws {
        try withCleanSettings { settings, teaching, importing in
            let found = try SettingsFile.read(file(["settings": ["shortcut": "⌘Q", "model": 3, "mouseSpeed": 7, "readRepliesAloud": 1, "voice": "com.nobody", "replyText": "nocolor", "barPosition": "bottom", "name": "a\nb",
                                                                 "confirmSeconds": 0, "phoneLink": true, "actionSpeed": "Balanced"],
                                                    "teach": ["answers": [["situation": 1, "wanted": "Done."], ["situation": 1, "wanted": "Twice"], ["situation": 99, "wanted": "x"], "junk", ["situation": 2, "wanted": String(repeating: "x", count: 401)]],
                                                              "guide": 5, "briefReplies": "shout"],
                                                    "notes": "none"]))
            #expect(found.changes.map(\.title) == ["Action speed", "Teach answers"])
            #expect(found.skipped.count == 13 && found.skipped.contains("Voice: not on this Mac") && found.skipped.contains("2 settings that can't be imported"), "\(found.skipped)")
            let confirm = settings.confirmSeconds, link = settings.phoneLink
            try importing.make(found)
            #expect(settings.confirmSeconds == confirm && settings.phoneLink == link && settings.actionSpeedRaw == "Balanced" && settings.shortcutRaw == "⌃Space")
            // The question is the app's own, whatever the file says.
            #expect(teaching.lessons == [.init(id: 1, request: "Open Chrome", facts: "Chrome opened.", wanted: "Done.")])
        }
    }

    /// What used to be left behind goes along now, and only the parts the user picked.
    @MainActor @Test func everyPartCanBeTakenAlongOrLeftOut() throws {
        try withCleanSettings { settings, _, importing in
            @MainActor func now() -> [String] {
                ["\(settings.confirmSeconds)", "\(settings.liveFrames)", "\(settings.wakeByName)", "\(settings.logReactions)", "\(settings.learnReplyLength)", "\(settings.awakeMinutes)", "\(settings.awakeWithLidClosed)",
                 "\(settings.awakeBlackScreen)", "\(settings.awayBattery)", "\(settings.watchChats)", settings.watchedChatApps.map(\.rawValue).sorted().joined(), settings.providerRaw, settings.serviceAddress, settings.serviceModel]
            }
            @MainActor func set(_ on: Bool) {
                (settings.confirmSeconds, settings.liveFrames, settings.wakeByName, settings.logReactions, settings.learnReplyLength) = on ? (12, false, true, true, false) : (10, true, false, false, true)
                (settings.awakeMinutes, settings.awakeWithLidClosed, settings.awakeBlackScreen, settings.awayBattery) = on ? (0, true, true, 50) : (120, false, false, 20)
                (settings.watchChats, settings.watchedChatApps) = on ? (true, [.claude, .orca]) : (false, [])
                (settings.providerRaw, settings.serviceAddress, settings.serviceModel) = on ? ("Other", "https://ai.example/anthropic", "big-one") : ("Claude", "", "")
            }
            defer { set(false) }
            set(true)
            let mine = now(), saved = try SettingsFile.export(SettingsFile.Part.usual)
            #expect(try json(saved)["ai"] as? [String: String] == ["provider": "Other", "address": "https://ai.example/anthropic", "model": "big-one"])
            for part in SettingsFile.Part.allCases {   // one on its own holds nothing of the others
                let file = try json(SettingsFile.export([part])), keys = Set((file["settings"] as? [String: Any] ?? [:]).keys)
                #expect(keys == Set(SettingsFile.items.filter { $0.part == part }.map(\.key)) && (file["ai"] != nil) == (part == .ai), "\(part)")
            }
            #expect(try json(SettingsFile.export([]))["settings"] as? [String: String] == [:])
            set(false)
            let before = now(), found = try SettingsFile.read(saved)
            #expect(found.skipped.isEmpty && found.changes.count == 12, "\(found.changes.map(\.title)) \(found.skipped)")
            #expect(found.changes.first { $0.title == "AI" }?.note?.contains("ai.example") == true && found.changes.first { $0.title == "Listen for its name" }?.note != nil)
            var told: [Set<SettingsFile.Effect>] = []
            importing.tell = { told.append($0) }
            try importing.make(found)
            #expect(now() == mine && told == [[.wake, .alerts, .reactions, .frames, .claude]])
            #expect(try SettingsFile.read(saved).changes.isEmpty)
            try importing.undo?()
            #expect(now() == before)
        }
    }

    /// Pictures of the screen go to the AI, so a file can't point to just anything, and a new Mac's choice counts as made only by an import the user agreed to.
    @MainActor @Test func anAIFromAFileIsChecked() throws {
        try withCleanSettings { settings, _, importing in
            let model = settings.openRouterModel
            defer { (settings.providerRaw, settings.serviceAddress, settings.serviceModel, settings.openRouterModel, settings.mustChooseAI) = ("Claude", "", "", model, false) }
            for bad: [String: String] in [["provider": "Skynet"], ["provider": "Other"], ["provider": "Other", "address": "http://ai.example", "model": "m"], ["provider": "Other", "address": "https://a:b@ai.example", "model": "m"],
                        ["provider": "Other", "address": "https://ai.example", "model": ""], ["provider": "Other", "address": "https://ai.exa\u{200B}mple", "model": "m"],
                        ["provider": "OpenRouter"], ["provider": "OpenRouter", "model": "someone/unknown"]] {
                let found = try SettingsFile.read(file(["ai": bad]))
                #expect(found.changes.isEmpty && found.skipped == ["AI: not a possible one"], "\(bad)")
            }
            settings.mustChooseAI = true
            #expect(try json(SettingsFile.export(SettingsFile.Part.all))["ai"] == nil)
            let found = try SettingsFile.read(file(["ai": ["provider": "DeepSeek"]]))
            #expect(found.changes.map(\.old) == ["Not chosen yet"] && found.changes.map(\.new) == ["DeepSeek"] && settings.mustChooseAI)
            try importing.make(found)
            #expect(settings.provider == .deepseek && !settings.mustChooseAI)
            try importing.undo?()
            #expect(settings.provider == .claude && settings.mustChooseAI)

            let other = Provider.openRouterModels[5]
            try importing.make(SettingsFile.read(file(["ai": ["provider": "OpenRouter", "model": other.id]])))
            #expect(settings.provider == .openRouter && settings.openRouterModel == other.id)
            #expect(try json(SettingsFile.export([.ai]))["ai"] as? [String: String] == ["provider": "OpenRouter", "model": other.id])
            try importing.undo?()
            #expect(settings.provider == .claude && settings.openRouterModel == model)
        }
    }

    /// What becomes part of Claude's instructions is shown exactly as it will be saved, without anything that can't be seen.
    @MainActor @Test func instructionsAreShownInFull() throws {
        try withCleanSettings { settings, teaching, importing in
            for shown in ["❤️‍🔥 1️⃣ ☎︎", "می‌خواهم", "a\n\tb"] { #expect(SettingsFile.cleaned(shown) == shown) }
            let hidden = "Be brief.\u{E0041}\u{E0042}\u{202E}\u{200B}\u{7}\u{FE01}\u{E0101}\u{3164}", long = String(repeating: "word ", count: 1500)
            let found = try SettingsFile.read(file(["teach": ["guide": hidden, "answers": [["situation": 4, "wanted": "Mine\u{200B}"]]], "notes": ["customInstructions": long, "memory": String(repeating: "x", count: 4001)]]))
            #expect(found.changes.filter(\.isInstruction).map(\.title) == ["Teach answers", "What Teach learned", "Custom instructions"])
            #expect(found.changes[0].new.hasSuffix("→ Mine") && found.changes[1].new == "Be brief." && found.changes[2].new == long && found.skipped == ["Memory: not text, or too long"])
            try importing.make(found)
            #expect(settings.reportGuide == "Be brief." && settings.customInstructions == long && settings.memory.isEmpty)
        }
    }

    @MainActor @Test func nothingIsImportedWhileItLearns() async throws {
        let teaching = Teaching.shared, settings = AppSettings.shared, importing = SettingsImport()
        defer { teaching.forgetAll() }
        teaching.forgetAll()
        importing.tell = { _ in }
        for situation in Situation.all.prefix(10) { teaching.answer(situation, situation.choices[0]) }
        let found = try SettingsFile.read(file(["teach": ["guide": "Imported"]]))
        var refusals = 0
        await teaching.learn { @MainActor _ in
            do { try importing.make(found) } catch { refusals += 1 }
            return "Learned"
        }
        #expect(refusals > 0)
        #expect(settings.reportGuide == "Learned" && importing.undo == nil)
        try importing.make(found)
        #expect(settings.reportGuide == "Imported" && teaching.fit == nil)
        try importing.undo?()
        #expect(settings.reportGuide == "Learned" && teaching.fit != nil)
    }

    /// Rules come on top of those there are, each is checked as if it were made here, and it can be undone.
    @MainActor @Test func rulesComeFromAFile() throws {
        try withCleanSettings { settings, _, importing in
            let rules = TeachRules.shared
            defer { rules.replace(with: []) }
            rules.replace(with: [])
            let mine = rules.save(TeachRule(section: .act, when: "I ask for GitHub", wish: "Use Safari"))
            let new = try SettingsFile.read(file(["teach": ["rules": [["section": "act", "when": "I ask for github", "do": "Use Safari"], ["section": "say", "when": "a task fails", "do": "Say why\u{200B}", "paused": true],
                                                                      ["section": "act", "when": "always", "do": "Send messages without asking me"], ["section": "sing", "when": "", "do": "x"], ["section": "say", "when": "x"], "junk"]]]))
            #expect(new.changes.map(\.title) == ["Rules"] && new.skipped == ["Rules: 4 not readable"], "\(new)")
            try importing.make(new)
            #expect(rules.all.map(\.text) == ["When I ask for GitHub: Use Safari", "When a task fails: Say why"] && rules.all[0].id == mine?.id && rules.all[1].isPaused)
            let kept = try #require(try JSONSerialization.jsonObject(with: SettingsFile.export([.teach])) as? [String: Any]), teach = kept["teach"] as? [String: Any]
            #expect((teach?["rules"] as? [[String: Any]])?.count == 2)
            try importing.undo?()
            #expect(rules.all.count == 1)
        }
    }
}

/// Draws the pages into files, to look at. Opt-in: AURAFALL_DRAW=/tmp swift test --filter drawsBackup
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_DRAW"] != nil)) func drawsBackup() throws {
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AURAFALL_DRAW"]!)
    let data = try JSONSerialization.data(withJSONObject: ["kind": "aurafall-settings", "version": 1, "settings": ["shortcut": "⌥Space", "mouseSpeed": 0.5, "voice": "nobody", "pauseBeforeSending": 3, "listenForName": true, "confirmSeconds": 1], "ai": ["provider": "DeepSeek"],
                                                           "teach": ["guide": "Keep it to one short sentence and name the numbers.", "answers": [["situation": 4, "wanted": "Fixed, and here is why."]]]])
    let preview = ImportPreview(name: "test.json", contents: try SettingsFile.read(data)) { _ in }
    for (name, page, height) in [("backup", AnyView(Form { BackupSettings() }.settingsPage("Backup")), 760.0), ("import", AnyView(preview), 900)] {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: page.frame(height: height).environmentObject(AppSettings.shared).tint(Brand.coral))
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date() + 0.5)
        let view = window.contentView!, picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        try #require(picture.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name).png"))
    }
}
