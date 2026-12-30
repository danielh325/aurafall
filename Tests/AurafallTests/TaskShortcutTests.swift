import SwiftUI
import Testing
@testable import Aurafall

private let noon = Date(timeIntervalSince1970: 1_798_372_800)   // Sunday 2026-12-27 12:00 UTC
private let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()

private func gpt(_ number: Int = 27) -> TaskShortcut {
    TaskShortcut(number: number, when: .condition("my GPT usage has reset"), action: "Send Continue in my ChatGPT chat", every: 5, giveUpMinutes: 120, place: .usage,
                 message: .init(text: "Continue", app: "ChatGPT", chat: "Sales report"))
}

@Test func aShortcutsNumberCountsOnlyWhenItIsAllThatWasSaid() {
    let heard: [(String, Int)] = [
        ("27", 27), ("27.", 27), ("27?", 27), ("Shortcut 27", 27), ("shortcut 27 please", 27), ("Shortcut twenty-seven, please.", 27), ("Twenty-seven.", 27), ("twenty seven", 27),
        ("two seven", 27), ("2 7", 27), ("Okay, shortcut number 27.", 27), ("Start shortcut 27.", 27), ("Run shortcut twenty-seven please", 27), ("Number 31", 31), ("#45", 45),
        ("Ten.", 10), ("Forty", 40), ("fourteen", 14), ("99", 99), ("Shortcut 27, thank you.", 27),
        ("二十七", 27), ("二十七。", 27), ("快捷任务二十七", 27), ("运行快捷方式27号", 27), ("二七", 27), ("十四", 14), ("四十", 40), ("廿七", 27), ("请运行快捷任务二十七号吧", 27), ("２７", 27), ("第三十一号", 31), ("十", 10),
    ]
    for (text, number) in heard { #expect(TaskShortcut.number(in: text) == number, "\(text)") }
    let notOne = ["Set the volume to 27", "27 minutes", "Wait 27 seconds", "Make shortcut 27", "What is shortcut 27?", "Delete shortcut 27", "Change shortcut 27 to check every 10 minutes",
                  "7", "seven", "100", "one hundred", "5", "twenty seven minutes", "start 27", "shortcut", "", "Open 27", "twenty twenty", "07", "zero seven", "2.7", "2:30", "27 28",
                  "把音量调到二十七", "二十七分钟", "一百", "七", "开始二十七", "一十", "零七", "二十七号快捷任务是什么"]
    for text in notOne { #expect(TaskShortcut.number(in: text) == nil, "\(text)") }
}

@MainActor @Test func aShortcutHasAllItsPartsAndIsReadBack() throws {
    func missing(_ a: [String: Any], over old: TaskShortcut? = nil, _ language: Language = .en) -> String? {
        do { _ = try TaskShortcut.read(a, over: old, number: 27, language: language); return nil } catch let missing as ScheduledTask.Missing { return missing.question } catch { return (error as? ToolError)?.message }
    }
    let full: [String: Any] = ["condition": "my GPT usage has reset", "then": "Send Continue in my ChatGPT chat", "check_minutes": 5, "give_up_minutes": 120, "look_in": "chatgpt usage",
                               "message": "Continue", "message_app": "ChatGPT", "message_chat": "Sales report"]
    #expect(missing(full) == nil)
    func without(_ keys: String...) -> [String: Any] { full.filter { !keys.contains($0.key) } }
    #expect(missing(without("check_minutes", "give_up_minutes"))?.contains("every 5 minutes, for 2 hours") == true)
    #expect(missing(without("give_up_minutes"))?.hasPrefix("When should I give up") == true && missing(without("condition"))?.contains("right away") == true)
    #expect(missing(without("condition"), .zh)?.contains("马上") == true && missing(without("look_in"))?.contains("look_in") == true)
    #expect(missing(["at": "23:30", "then": "run the tests"])?.contains("how long may I still try") == true)
    #expect(missing(["right_away": true, "then": "run the tests"]) == nil && missing(["at": "25:00", "then": "x", "give_up_minutes": 60]) != nil)

    let made = try TaskShortcut.read(full, number: 27, language: .en)
    #expect(made == { var same = gpt(); same.id = made.id; return same }())
    let heard = made.readBack(in: .en)
    for part in ["Shortcut 27.", "When: my GPT usage has reset.", "Then: Send Continue in my ChatGPT chat.", "Look in: ChatGPT usage.", "Check: every 5 minutes.", "Give up: after 2 hours.", "It sends “Continue” to “Sales report” in ChatGPT.", "stays awake"] {
        #expect(heard.contains(part), "\(part)")
    }
    #expect(made.readBack(in: .en, starting: true).contains("without asking again") && made.readBack(in: .zh).hasPrefix("27 号快捷任务。当：my GPT usage has reset。"))

    // Only what is named changes.
    let often = try TaskShortcut.read(["check_minutes": 10], over: made, number: 27, language: .en)
    #expect(often.every == 10 && often.giveUpMinutes == 120 && often.message == made.message && often.when == made.when && often.id == made.id)
    let later = try TaskShortcut.read(["at": "23:30", "give_up_minutes": 60], over: made, number: 27, language: .en)
    #expect(later.when == .at(hour: 23, minute: 30) && later.every == nil && later.place == nil && later.giveUpMinutes == 60)
    #expect(missing(["at": "23:30"], over: made)?.contains("how long may I still try") == true)   // two hours to wait isn't one hour more to try
    let now = try TaskShortcut.read(["right_away": true], over: made, number: 27, language: .en)
    #expect(now.when == .now && now.giveUpMinutes == nil && now.every == nil && now.readBack(in: .en).contains("When: right away."))
}

@Test func eachStartMakesAScheduledTaskThatCountsFromTheYes() throws {
    let saved = gpt(), condition = try saved.task(now: noon, language: .zh, calendar: utc)
    #expect(condition.trigger == .condition("my GPT usage has reset") && condition.giveUp == noon + 7200 && condition.every == 5 && condition.place == .usage)
    #expect(condition.shortcut == saved.id && condition.made == noon)
    #expect(condition.message == saved.message && condition.language == .zh && condition.problem(now: noon) == nil)
    var timed = gpt()
    (timed.when, timed.giveUpMinutes) = (.at(hour: 9, minute: 0), 60)
    let morning = try timed.tidied.task(now: noon, calendar: utc)
    #expect(morning.at == noon + 21 * 3600 && morning.giveUp == noon + 22 * 3600 && morning.every == nil && morning.place == nil)   // the next 09:00 is tomorrow's
    let soon = try TaskShortcut(number: 12, when: .now, action: "Open Notes").task(now: noon)
    #expect(soon.trigger == .now && soon.giveUp == noon + TaskShortcut.rightAwayLimit && soon.problem(now: noon) == nil)
    #expect(TaskShortcut(number: 9, when: .now, action: "x").problem() != nil && TaskShortcut(number: 12, when: .now, action: " ").problem() != nil)
    #expect(TaskShortcut(number: 12, when: .condition("x"), action: "y", every: 5, giveUpMinutes: 60).problem() == "Choose where to look.")
}

@MainActor @Test func aTakenNumberIsNeverWrittenOver() throws {
    let defaults = UserDefaults(suiteName: NSTemporaryDirectory() + "shortcuts-\(UUID().uuidString)")!
    let store = TaskShortcuts(defaults: defaults, scheduler: TaskScheduler(defaults: defaults))
    #expect(store.free() == 10)
    let first = try store.save(gpt())
    #expect(store.free(after: 27) == 28 && store.free() == 10)
    #expect(throws: ToolError.self) { try store.save(gpt()) }   // another one under 27
    #expect(store.taken(27)?.contains("“Send Continue in my ChatGPT chat”. 28 is free.") == true && store.taken(27, by: first.id) == nil)
    var moved = first
    moved.number = 31
    try store.save(moved)
    #expect(store.all.map(\.number) == [31] && store.with(31)?.id == first.id)
    try store.save(TaskShortcut(number: 12, when: .now, action: "Open Notes"))
    #expect(store.all.map(\.number) == [12, 31])
    #expect(TaskShortcuts(defaults: defaults, scheduler: store.scheduler).all == store.all)   // after a restart
    store.remove(first.id)
    #expect(store.all.map(\.number) == [12])
    for n in TaskShortcut.numbers where n != 12 { try store.save(TaskShortcut(number: n, when: .now, action: "x")) }
    #expect(store.free() == nil)
}

@MainActor @Test func theShortcutFormSavesOnlyWhenItIsComplete() throws {
    var draft = TaskDraft(shortcut: 27)
    #expect(draft.isShortcut && draft.problem() != nil)
    (draft.condition, draft.place, draft.action) = ("my GPT usage has reset", .usage, "Send Continue in my ChatGPT chat")
    #expect(draft.problem() == "Choose how often to check.")
    draft.every = 5
    #expect(draft.problem() == "Choose when to give up.")
    draft.giveUpMinutes = 120
    #expect(draft.problem() == nil)
    (draft.sends, draft.message, draft.messageApp, draft.chat) = (true, "Continue", "ChatGPT", "Sales report")
    let made = try #require(draft.shortcut)
    #expect(made == { var same = gpt(); same.id = made.id; return same }())
    #expect(TaskDraft(made).shortcut == made)
    draft.number = 9
    #expect(draft.problem()?.contains("10 to 99") == true)
    (draft.number, draft.kind) = (27, .now)
    #expect(draft.problem() == nil && draft.shortcut?.giveUpMinutes == nil && draft.shortcut?.place == nil)
    draft.kind = .time
    draft.at = try #require(Calendar.current.date(bySettingHour: 23, minute: 30, second: 0, of: Date()))
    #expect(draft.shortcut?.when == .at(hour: 23, minute: 30) && draft.problem() == nil)   // the time to give up is kept as a length
    #expect(TaskDraft().isShortcut == false)
}

extension SharedAgentTests {
    /// The number goes straight to the shortcut, never to Claude, and one yes starts it.
    @MainActor @Test func aShortcutStartsAfterOneYes() async throws {
        let session = Session.shared, scheduler = TaskScheduler.shared, store = TaskShortcuts.shared, hands = scheduler.hands, wait = PhoneLink.confirmSeconds
        AppSettings.shared.speakReplies = false
        AppSettings.shared.confirmLevels[.shortcuts] = .ask
        defer {
            AppSettings.shared.confirmLevels = [:]
            (scheduler.hands, PhoneLink.confirmSeconds, session.phase, session.reply, AppSettings.shared.speakReplies) = (hands, wait, .idle, nil, true)
            scheduler.tasks.forEach { scheduler.remove($0.id) }
            store.replace(with: [])
        }
        session.transcript = []
        scheduler.hands.look = { _ in .init(text: "Building, 40% done") }
        scheduler.hands.ask = { _, _ in #"{"answer":"not_met","evidence":""}"# }
        (scheduler.hands.holdAwake, scheduler.hands.ticks) = ({ _ in }, false)
        PhoneLink.confirmSeconds = 20
        func settled() async -> Bool { await AppControl.waitUntil(3) { session.phase == .idle && session.confirmID == nil } }

        session.submit("27")
        #expect(await settled() && session.reply == "There is no shortcut 27." && !session.transcript.isEmpty && scheduler.tasks.isEmpty)
        let shortcut = try store.save(TaskShortcut(number: 27, when: .condition("the build is done"), action: "Tell me", every: 5, giveUpMinutes: 120, place: .app("Terminal")))
        for (said, isYes) in [("No.", false), ("Yes, start it.", true)] {
            session.submit("Shortcut twenty-seven, please.")
            #expect(await AppControl.waitUntil(3) { session.confirmID != nil })
            if case .confirming(let what) = session.phase { #expect(what.hasPrefix("Shortcut 27. When: the build is done.") && what.hasSuffix("Start it?"), "\(what)") } else { Issue.record("nothing was asked") }
            #expect(session.confirmsTask && session.confirmNeedsYes)
            session.submit(said)
            #expect(await settled())
            #expect(scheduler.waiting.count == (isYes ? 1 : 0), "\(said)")
        }
        let task = try #require(scheduler.waiting.first)
        #expect(task.shortcut == shortcut.id && task.giveUp > Date() + 119 * 60 && task.giveUp < Date() + 121 * 60 && task.every == 5 && task.before == "Building, 40% done")
        #expect(session.reply?.hasPrefix("Okay, shortcut 27 is waiting: I'll check every 5 minutes until") == true)
        // Not twice, and an edit counts from the next start.
        session.submit("27")
        #expect(await settled() && session.reply == "Shortcut 27 is already waiting." && scheduler.waiting.count == 1)
        var changed = shortcut
        changed.every = 10
        try store.save(changed)
        #expect(scheduler.waiting.first?.every == 5)
        scheduler.tasks.forEach { scheduler.remove($0.id) }

        // While a question waits for its answer, the number is that answer.
        let answer = Task { await session.ask("How many minutes?") }
        #expect(await AppControl.waitUntil(3) { if case .asking = session.phase { true } else { false } })
        session.submit("27")
        let answered = await AppControl.waitUntil(3) { if case .asking = session.phase { false } else { true } }
        if !answered { session.stop() }   // never left waiting
        #expect(answered && session.confirmID == nil)
        #expect(await answer.value == "27")
        session.phase = .idle

        // No answer is a no, and in Mandarin it is asked in Mandarin.
        PhoneLink.confirmSeconds = 0.5
        session.submit("二十七")
        #expect(await AppControl.waitUntil(3) { session.confirmID != nil })
        if case .confirming(let what) = session.phase { #expect(what.hasPrefix("27 号快捷任务。当：the build is done。") && what.hasSuffix("要开始吗？"), "\(what)") } else { Issue.record("nothing was asked") }
        #expect(await AppControl.waitUntil(3) { session.reply == "好的，27 号快捷任务没有开始。" } && scheduler.tasks.isEmpty)

        // Claude gets no head start on it.
        #expect(session.isInstant("27") && session.isInstant("二十七"))
    }

    /// By voice, Claude passes on what was said; the user hears all of it, and one yes saves it.
    @MainActor @Test func shortcutsAreMadeAndChangedByVoiceWithOneYes() async throws {
        let session = Session.shared, store = TaskShortcuts.shared, wait = PhoneLink.confirmSeconds
        AppSettings.shared.speakReplies = false
        defer { (PhoneLink.confirmSeconds, session.phase, session.reply, AppSettings.shared.speakReplies) = (wait, .idle, nil, true); store.replace(with: []) }
        session.transcript = []
        PhoneLink.confirmSeconds = 20
        /// What Claude was told, and what the user was asked, after `answer`.
        func call(_ a: [String: Any], answer: Bool? = true) async -> (result: ToolResult, asked: String?) {
            let result = Task { await Tools.call(TaskShortcut.toolName, a) }
            var asked: String?
            if let answer, await AppControl.waitUntil(3, { session.confirmID != nil }) {
                if case .confirming(let what) = session.phase { asked = what }
                session.resolveConfirm(answer)
            }
            let done = await result.value
            session.phase = .idle
            return (done, asked)
        }
        let wish: [String: Any] = ["action": "save", "number": 27, "condition": "my GPT usage has reset", "then": "Send Continue in my ChatGPT chat", "look_in": "chatgpt usage",
                                   "message": "Continue", "message_app": "ChatGPT", "message_chat": "Sales report", "check_minutes": 5, "give_up_minutes": 120]
        let missing = await call(wish.filter { $0.key != "give_up_minutes" }, answer: nil)
        #expect(missing.result.isError && missing.result.text.contains("When should I give up? I suggest after 2 hours.") && store.all.isEmpty)
        #expect(await call(wish, answer: false).result.isError && store.all.isEmpty)
        let saved = await call(wish)
        #expect(!saved.result.isError && saved.asked?.hasPrefix("Shortcut 27. When: my GPT usage has reset.") == true && saved.asked?.hasSuffix("Save it?") == true && store.with(27) != nil)
        #expect(TaskScheduler.shared.tasks.isEmpty)   // saving starts nothing

        // A taken number is never written over without asking, and a free one is suggested.
        let taken = await call(wish.merging(["then": "Say hi"]) { $1 }.filter { !$0.key.hasPrefix("message") }, answer: nil)
        #expect(taken.result.isError && taken.result.text.contains("27 is taken by “Send Continue in my ChatGPT chat”. 28 is free.") && store.with(27)?.action == "Send Continue in my ChatGPT chat")
        let free = await call(["action": "save", "right_away": true, "then": "Open my notes"])
        #expect(free.asked?.hasPrefix("Shortcut 10. When: right away.") == true && store.with(10)?.when == .now)

        // Only the named part changes; the whole of it is read back.
        let often = await call(["action": "change", "number": 27, "check_minutes": 10])
        #expect(often.asked?.contains("Check: every 10 minutes.") == true && often.asked?.contains("Give up: after 2 hours.") == true && store.with(27)?.every == 10 && store.with(27)?.message?.text == "Continue")
        let refused = await call(["action": "move", "number": 27, "to": 10], answer: nil)
        #expect(refused.result.isError && refused.result.text.contains("10 is taken") && store.with(27) != nil)
        let moved = await call(["action": "move", "number": 27, "to": 31])
        #expect(moved.asked?.hasPrefix("Shortcut 27 becomes shortcut 31.") == true && store.with(31) != nil && store.with(27) == nil)
        for look in [["action": "show", "number": 31], ["action": "list"]] as [[String: Any]] {
            let seen = await call(look, answer: nil)
            #expect(!seen.result.isError && seen.result.text.contains("Shortcut 31.") && session.confirmID == nil && store.all.count == 2)
        }
        #expect(await call(["action": "delete", "number": 31], answer: false).result.isError && store.with(31) != nil)
        let deleted = await call(["action": "delete", "number": 31])
        #expect(deleted.asked == "Delete shortcut 31: “Send Continue in my ChatGPT chat”?" && store.with(31) == nil)
        #expect(await call(["action": "show", "number": 31], answer: nil).result.isError)
    }

    /// The phone needs nothing new: it sends the words, and the Mac asks. A yes from a locked phone doesn't count.
    @MainActor @Test func aPhoneStartsAShortcutButNotWhileLocked() async throws {
        let scene = try await PhoneScene(), scheduler = TaskScheduler.shared, store = TaskShortcuts.shared, hands = scheduler.hands
        AppSettings.shared.farConfirmLevels[.shortcuts] = .ask   // on a phone that one counts, not the Mac's
        defer { AppSettings.shared.farConfirmLevels = [:]; scheduler.hands = hands; scheduler.tasks.forEach { scheduler.remove($0.id) }; store.replace(with: []); scene.end() }
        (scheduler.hands.holdAwake, scheduler.hands.ticks) = ({ _ in }, false)
        PhoneLink.confirmSeconds = 20
        let phone = try scene.pair()
        try store.save(TaskShortcut(number: 42, when: .at(hour: 23, minute: 59), action: "Turn on Do Not Disturb", giveUpMinutes: 30))
        #expect(try await scene.say("42", phone.token).json["status"] as? String == "accepted")
        #expect(await AppControl.waitUntil(3) { scene.session.confirmID != nil })
        let state = scene.link.state(for: phone.id), asked = (state["confirm"] as? [String: Any])?["what"] as? String
        #expect(asked?.hasPrefix("Shortcut 42. When: ") == true && asked?.hasSuffix("Start it?") == true, "\(asked ?? "")")
        let locked = try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString, "X-Locked": "1"], try JSONSerialization.data(withJSONObject: ["text": "Yes, start it."]))
        #expect(locked.json["status"] as? String == "locked" && scene.session.confirmID != nil && scheduler.tasks.isEmpty)
        #expect(try await scene.say("Yes, start it.", phone.token).json["status"] as? String == "accepted")
        #expect(await AppControl.waitUntil(3) { scheduler.waiting.count == 1 })
        #expect(scheduler.waiting.first?.phone == phone.id && scheduler.waiting.first?.at != nil && scene.agent.isAtWork == false)
    }
}

extension SharedAgentTests {
    /// The user made it, so at first its number is enough. Not so if it costs money, or if anybody could have said it into a locked phone.
    @MainActor @Test func aShortcutsNumberIsEnough() async throws {
        let scene = try await PhoneScene(), scheduler = TaskScheduler.shared, store = TaskShortcuts.shared, hands = scheduler.hands, session = scene.session
        defer { scheduler.hands = hands; scheduler.tasks.forEach { scheduler.remove($0.id) }; store.replace(with: []); scene.end() }
        (scheduler.hands.holdAwake, scheduler.hands.ticks) = ({ _ in }, false)
        PhoneLink.confirmSeconds = 20
        AppSettings.shared.speakReplies = false
        let phone = try scene.pair()
        try store.save(TaskShortcut(number: 42, when: .at(hour: 23, minute: 59), action: "Turn on Do Not Disturb", giveUpMinutes: 30))
        try store.save(TaskShortcut(number: 43, when: .at(hour: 23, minute: 59), action: "Order a pizza from Luigi's", giveUpMinutes: 30))
        func clear() { scheduler.tasks.forEach { scheduler.remove($0.id) }; session.stop(); (session.phase, session.reply) = (.idle, nil) }

        session.submit("42")
        #expect(await AppControl.waitUntil(3) { scheduler.waiting.count == 1 } && session.confirmID == nil)
        clear()
        #expect(try await scene.say("42", phone.token).json["status"] as? String == "accepted")
        #expect(await AppControl.waitUntil(3) { scheduler.waiting.count == 1 } && session.confirmID == nil)
        clear()
        _ = try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString, "X-Locked": "1"], try JSONSerialization.data(withJSONObject: ["text": "42"]))
        #expect(await AppControl.waitUntil(3) { session.confirmID != nil } && scheduler.tasks.isEmpty)
        clear()
        session.submit("43")
        #expect(await AppControl.waitUntil(3) { session.confirmID != nil && session.confirmsStrictly } && scheduler.tasks.isEmpty)
        session.submit("Okay.")
        #expect(session.confirmID != nil)
        session.submit("Yes, start it.")
        #expect(await AppControl.waitUntil(3) { scheduler.waiting.count == 1 })
        clear()

        // Whatever is chosen, what comes through a locked phone waits for its owner.
        (AppSettings.shared.confirmLevels, AppSettings.shared.farConfirmLevels) = ([.sending: .never], [.sending: .never])
        defer { (AppSettings.shared.confirmLevels, AppSettings.shared.farConfirmLevels) = ([:], [:]) }
        for isLocked in [false, true] {
            _ = try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString, "X-Locked": isLocked ? "1" : ""], try JSONSerialization.data(withJSONObject: ["text": "tell Sam I'm late"]))
            let answer = Task { await session.confirm("Send “I'm late” to Sam", kinds: [.sending], seconds: 0.1) }
            if isLocked { #expect(await AppControl.waitUntil(3) { session.confirmID != nil } && session.confirmNeedsYes); session.resolveConfirm(false) }
            #expect(await answer.value == !isLocked)
            clear()
        }
    }
}

extension SharedAgentTests {
    /// Shortcuts go into the backup and come back from it, without starting anything. An older file has none, and takes none away.
    @MainActor @Test func shortcutsArePartOfTheBackup() throws {
        let store = TaskShortcuts.shared, scheduler = TaskScheduler.shared, importing = SettingsImport()
        importing.tell = { _ in }
        defer { store.replace(with: []) }
        let without = try #require(try JSONSerialization.jsonObject(with: SettingsFile.export(SettingsFile.Part.usual)) as? [String: Any])
        #expect(without["shortcuts"] == nil)
        let mine = try store.save(gpt()), quick = try store.save(TaskShortcut(number: 12, when: .now, action: "Open Notes"))
        let saved = try SettingsFile.export(SettingsFile.Part.usual)
        let file = try #require(try JSONSerialization.jsonObject(with: saved) as? [String: Any])
        #expect((file["shortcuts"] as? [Any])?.count == 2)

        // An older file, or one from a Mac without shortcuts, leaves them as they are.
        let older = try JSONSerialization.data(withJSONObject: ["kind": "aurafall-settings", "version": 1, "settings": [:] as [String: Any]])
        #expect(try SettingsFile.read(older).changes.isEmpty && store.all.count == 2)
        #expect(try SettingsFile.read(saved).changes.isEmpty)   // the same ones again

        // Onto another Mac: added to what is there, a number in both replaced, and nothing started.
        store.replace(with: [TaskShortcut(number: 12, when: .now, action: "Open Calendar"), TaskShortcut(number: 50, when: .now, action: "Lock my Mac")])
        let tasks = scheduler.tasks.count, found = try SettingsFile.read(saved), change = try #require(found.changes.first { $0.title == "Shortcuts" })
        #expect(found.skipped.isEmpty && change.isInstruction && change.new.contains("Send Continue") && change.old.contains("Open Calendar"))
        try importing.make(found)
        #expect(store.all.map(\.number) == [12, 27, 50] && store.with(12)?.action == "Open Notes" && store.with(27)?.message == mine.message && store.with(12)?.id != quick.id)
        #expect(scheduler.tasks.count == tasks)
        try importing.undo?()
        #expect(store.all.map(\.action) == ["Open Calendar", "Lock my Mac"])

        // What can't be a shortcut is left out and listed.
        var broken = file
        broken["shortcuts"] = [["number": 5, "when": ["now": [:] as [String: Any]], "action": "x", "id": UUID().uuidString, "keepsAwake": true], "hello", (file["shortcuts"] as! [Any])[0]]
        let partly = try SettingsFile.read(try JSONSerialization.data(withJSONObject: broken))
        #expect(partly.skipped == ["Shortcuts: 2 not readable"] && partly.changes.count == 1)
    }
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_DRAW"] != nil)) func drawsShortcuts() async throws {
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AURAFALL_DRAW"]!)
    let defaults = UserDefaults(suiteName: NSTemporaryDirectory() + "shortcuts-\(UUID().uuidString)")!, scheduler = TaskScheduler(defaults: defaults)
    let store = TaskShortcuts(defaults: defaults, scheduler: scheduler)
    try store.save(gpt())
    try store.save(TaskShortcut(number: 12, when: .now, action: "Open my notes for today"))
    try store.save(TaskShortcut(number: 40, when: .at(hour: 23, minute: 30), action: "Turn on Do Not Disturb", giveUpMinutes: 60))
    for (name, page, size) in [("shortcuts", AnyView(TaskSettings(scheduler: scheduler, shortcuts: store)), NSSize(width: 720, height: 640)),
                               ("shortcut-editor", AnyView(TaskEditor(draft: TaskDraft(gpt(27)), scheduler: scheduler, shortcuts: store) {}), NSSize(width: 520, height: 460))] {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: page.environmentObject(AppSettings.shared).tint(Brand.coral))
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        let view = window.contentView!, picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        try #require(picture.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name).png"))
    }
}
