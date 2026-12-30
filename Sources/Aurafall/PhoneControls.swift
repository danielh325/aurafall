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
    var isLocked: () -> Bool = { Voice.isScreenLocked() }
    let scheduler: TaskScheduler, shortcuts: TaskShortcuts, routines: SavedRoutines, away: Away
    var settings: AppSettings { .shared }

    init(scheduler: TaskScheduler? = nil, shortcuts: TaskShortcuts? = nil, routines: SavedRoutines? = nil, away: Away? = nil) {
        (self.scheduler, self.shortcuts, self.routines, self.away) = (scheduler ?? .shared, shortcuts ?? .shared, routines ?? .shared, away ?? .shared)
    }

    // MARK: Asking and changing

    private var seq = Int(Date().timeIntervalSince1970 * 1000)   // keeps rising when the app is opened again
    nonisolated static let waits: TimeInterval = 20
    private static let looksEvery: Duration = .milliseconds(500)

    /// What was sent last in each language, and its tag.
    private var last: [Language: (stamp: String, tag: String)] = [:]

    /// All pages, and a tag that is the same as long as they are. Something changed and changed back gets a new one: a phone may have seen what was in between.
    func pages(in language: Language) -> (json: JSON, tag: String) {
        let json: JSON = ["pages": all(Words(isChinese: language.isChinese)), "forms": forms(Words(isChinese: language.isChinese))], stamp = Self.stamp(json)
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

    /// `body`: `{"set": {key: value}}` or `{"do": …, "on": …, "values": {…}, "was": …}`, with `"owner": true` once the phone has checked, and `"sure": true` after a yes to what it was asked.
    func change(_ body: JSON, in language: Language, from phone: UUID?, isPhoneLocked: Bool = false) async -> JSON {
        let words = Words(isChinese: language.isChinese), outcome: Outcome
        do {
            if isPhoneLocked { throw ToolError.failed("Unlock your phone first.") }
            let hasOwner = body["owner"] as? Bool == true
            if let wishes = body["set"] as? JSON { outcome = try set(wishes, hasOwner: hasOwner) }
            else if let what = body["do"] as? String {
                outcome = try await act(what, on: body["on"] as? String ?? "", body["values"] as? JSON ?? [:], was: body["was"] as? String, isSure: body["sure"] as? Bool == true, hasOwner: hasOwner, phone: phone, words)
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

    /// Someone may have changed it at the Mac while it was open on the phone, and that mustn't be written over.
    private func check(_ was: String?, _ now: JSON) throws {
        guard was == nil || was == Self.stamp(now) else { throw ToolError.failed("This has changed on your Mac in the meantime. Open it again.") }
    }

    private func act(_ what: String, on id: String, _ values: JSON, was: String?, isSure: Bool, hasOwner: Bool, phone: UUID?, _ t: Words) async throws -> Outcome {
        let gone = ToolError.failed("That isn't there any more.")
        func task() throws -> ScheduledTask { guard let n = Int(id), let task = scheduler.tasks.first(where: { $0.id == n }) else { throw gone }; return task }
        func shortcut() throws -> TaskShortcut { guard let found = shortcuts.all.first(where: { $0.id.uuidString == id }) else { throw gone }; return found }
        func rule() throws -> TeachRule { guard let found = UUID(uuidString: id).flatMap(TeachRules.shared.rule) else { throw gone }; return found }
        func routine() throws -> SavedRoutine { guard let found = routines.with(id) else { throw gone }; return found }
        func section() throws -> TeachRule.Section { guard let found = TeachRule.Section(rawValue: id) else { throw gone }; return found }

        switch what {
        // Tasks
        case "task.add":
            var made = try Self.task(from: values, over: TaskDraft())
            made.phone = phone   // so it hears what came of it
            try scheduler.add(try await scheduler.prepared(made))
            return .done(t("It's waiting now.", "已经开始等待。"))
        case "task.edit":
            func current() throws -> ScheduledTask {
                let old = try task()
                guard old.state == .waiting else { throw ToolError.failed("It isn't waiting any more, so it can't be changed.") }
                guard scheduler.editing != old.id else { throw ToolError.failed("It is being changed on your Mac right now.") }
                try check(was, Self.values(of: TaskDraft(old, asNew: false), old))
                return old
            }
            let old = try current()
            var made = try Self.task(from: values, over: TaskDraft(old, asNew: false))
            if made.message != old.message { made.page = nil }   // that was another chat
            let prepared = try await scheduler.prepared(made)
            _ = try current()   // looking takes a while, and it may have begun
            try scheduler.add(prepared)
            return .done(t("Saved.", "已保存。"))
        case "task.cancel": let old = try task(); guard !old.state.isOver else { throw gone }; scheduler.cancel(old.id); return .done()
        case "task.run": let old = try task(); guard old.state == .waiting else { throw gone }; try scheduler.runNow(old.id); return .done(t("Starting it now.", "现在开始执行。"))
        case "task.remove": let old = try task(); guard old.state.isOver else { throw gone }; scheduler.remove(old.id); return .done()
        // Shortcuts
        case "shortcut.add":
            try shortcuts.save(try Self.shortcut(from: values, over: TaskDraft(shortcut: nil)))
            return .done(t("Saved. Say or type its number to start it.", "已保存。说出或输入编号即可开始。"))
        case "shortcut.edit":
            let old = try shortcut(), isStarted = shortcuts.started(old) != nil
            try check(was, Self.values(of: TaskDraft(old), nil))
            try shortcuts.save(try Self.shortcut(from: values, over: TaskDraft(old)))
            return .done(isStarted ? t("Saved. The task already started from it keeps the version you confirmed.", "已保存。已经开始的那个任务仍按你当时确认的内容执行。") : t("Saved.", "已保存。"))
        case "shortcut.delete": shortcuts.remove(try shortcut().id); return .done()
        // Routines
        case "routine.rename":
            let old = try routine(), phrase = old.written(Self.text(values["phrase"], 200))
            if let problem = routines.problem(phrase, for: old) { throw ToolError.failed(problem) }
            if !isSure, let warning = Routine.precedence(over: SavedRoutine.trimmed(phrase)) { return .ask(t.own(warning) + t(" Save it anyway?", "仍要保存吗？")) }
            if let problem = routines.rename(old, to: phrase) { throw ToolError.failed(problem) }
            return .done(t("Saved.", "已保存。"))
        case "routine.relearn":
            let old = try routine()
            guard !isLocked() else { throw ToolError.failed("Your Mac is locked.") }
            if let problem = await Relearn.shared.start(old, request: Self.text(values["request"], ScheduledTask.textLimit), from: phone) { throw ToolError.failed(problem) }
            return .done(t("Your Mac is doing it now. If it works, the new steps are saved.", "Mac 正在执行。成功后会保存新的步骤。"))
        case "routine.forget": routines.forget(try routine().words); return .done()
        // Teach
        case "rule.add", "rule.edit":
            var new = what == "rule.edit" ? try rule() : TeachRule(section: try section(), when: "", wish: "")
            if what == "rule.edit" { try check(was, Self.values(of: new)) }
            new = try Self.rule(from: values, over: new)
            if !isSure, let question = overlap(new, t) { return .ask(question) }
            TeachRules.shared.save(new)
            return .done(t("Saved.", "已保存。"))
        case "rule.pause", "rule.resume": TeachRules.shared.pause(try rule().id, what == "rule.pause"); return .done()
        case "rule.delete": TeachRules.shared.delete(try rule().id); return .done()
        case "merge.undo":
            guard let merge = TeachMerge.shared.done.first(where: { $0.id.uuidString == id }) else { throw gone }
            TeachMerge.shared.undo(merge)
            return .done()
        // Stay awake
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

    private func overlap(_ rule: TeachRule, _ t: Words) -> String? {
        let others = TeachRules.shared.overlaps(rule).prefix(3).map { "• \($0.text)" }
        return others.isEmpty ? nil : t("You already have this about the same thing:", "关于同一件事，你已经有：") + "\n" + others.joined(separator: "\n") + "\n" + t("If they disagree, it asks you. Save it anyway?", "如果互相矛盾，它会问你。仍要保存吗？")
    }

    // MARK: Small things

    /// The same for the same content, whenever it is made.
    static func stamp(_ json: JSON) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else { return "" }
        return SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func text(_ raw: Any?, _ limit: Int) -> String {
        String(SettingsFile.cleaned(raw as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit + 1))   // one more, so that what is too long is still refused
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
            "This has changed on your Mac in the meantime. Open it again.": "它刚刚在 Mac 上被修改了。请重新打开。",
            "It isn't waiting any more, so it can't be changed.": "它已经不在等待，所以不能修改。",
            "It is being changed on your Mac right now.": "正在 Mac 上修改它。",
            "The test with the lid closed is running on your Mac.": "Mac 正在进行合盖测试。",
            "Your Mac is locked.": "Mac 已锁定。",
            "\(AppName.current) is busy. Try again in a moment.": "\(AppName.current) 正忙。请稍后再试。",
            "What it asks you first is set in Confirmations.": "要先询问你什么，在“确认”中设置。",
            // Tasks and shortcuts
            "Say what to do.": "请写下要做什么。", "Say when to do it.": "请写下什么时候做。", "That is too long.": "太长了。", "Something is missing.": "还缺少内容。",
            "Choose how often to check, from 1 minute to 12 hours.": "请选择多久检查一次，从 1 分钟到 12 小时。", "Choose how often to check.": "请选择多久检查一次。",
            "Choose where to look.": "请选择在哪里查看。", "The page needs its whole address, starting with https.": "请填写完整网址，以 https 开头。",
            "That time is over.": "这个时间已经过了。", "Giving up has to come after the set time.": "放弃的时间必须晚于设定的时间。", "The time to give up is over.": "放弃的时间已经过了。",
            "That is more than a week away.": "超过一周了。", "A message needs its words, the app and the chat.": "消息需要内容、应用和聊天名称。",
            "Choose when to give up.": "请选择什么时候放弃。", "Choose how long it may still try.": "请选择之后还可以尝试多久。",
            "Choose a number from 10 to 99.": "请选择 10 到 99 之间的编号。", "A shortcut's number is from 10 to 99.": "快捷任务的编号是 10 到 99。",
            "That isn't a time of day.": "这不是有效的时间。", "Giving up has to be from 1 minute to a week.": "放弃的时间必须在 1 分钟到一周之间。",
            "There are already 20 tasks waiting. Cancel one first.": "已经有 20 个任务在等待。请先取消一个。",
            // Routines and rules
            "Write what you want to say.": "请写下你想说的话。", "This routine has changed in the meantime.": "这个流程已经被修改了。", "Write what it should do.": "请写下它要做什么。",
            "Leave out words like “this” or “again”. They mean something else every time.": "请不要用“这个”或“再来一次”这样的词，它们每次的意思都不同。",
            "Say what you mean without words like “this” or “again”. They mean something else every time.": "请不要用“这个”或“再来一次”这样的词，它们每次的意思都不同。",
            "These steps need their old phrase. Relearn them, then change it.": "这些步骤需要原来的说法。请先重新学习，再修改。",
            "\(AppName.current) has a built-in command for this, which goes first.": "\(AppName.current) 已有同样的内置指令，会优先执行。",
            "In a browser, \(AppName.current) has a built-in command for this, which goes first.": "在浏览器中，\(AppName.current) 已有同样的内置指令，会优先执行。",
            "After a reply, this counts as a comment on it.": "在回复之后说这句话，会被当作对回复的评价。",
            "You corrected this request before, so the AI does it each time.": "你以前纠正过这个请求，所以每次都由 AI 执行。",
            "Say when it counts, or choose Always.": "请写下什么时候适用，或选择“始终”。", "That's too long. Keep it to a sentence.": "太长了，请只写一句话。",
            "What \(AppName.current) asks you first is set in Settings › Confirmations, and passwords can't be taught.": "要先询问你什么，在“确认”中设置；密码不能写进规则。",
        ]
    }
}
