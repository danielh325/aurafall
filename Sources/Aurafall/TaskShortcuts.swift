import Foundation

/// The saved shortcuts, and what is done with them by voice. Starting one makes a scheduled task, so it is waited for and done like any other.
@MainActor
final class TaskShortcuts: ObservableObject {
    static let shared = TaskShortcuts()
    private static let key = "taskShortcuts"

    /// Sorted by number.
    @Published private(set) var all: [TaskShortcut] { didSet { if all != oldValue { save() } } }
    let scheduler: TaskScheduler
    private let defaults: UserDefaults
    /// When the user didn't agree to a change.
    private var declined: [Date] = []

    init(defaults: UserDefaults = .app, scheduler: TaskScheduler? = nil) {
        (self.defaults, self.scheduler) = (defaults, scheduler ?? .shared)
        all = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([TaskShortcut].self, from: $0) } ?? []
    }

    private func save() {
        do { defaults.set(try JSONEncoder().encode(all), forKey: Self.key) } catch { NSLog("Aurafall shortcuts: couldn't save them: \(error)") }
    }

    func with(_ number: Int) -> TaskShortcut? { all.first { $0.number == number } }

    /// The first free number after `near`, or from the lowest one.
    func free(after near: Int? = nil) -> Int? {
        let used = Set(all.map(\.number)), start = near.map { $0 + 1 } ?? TaskShortcut.numbers.lowerBound
        return (Array(start...max(start, TaskShortcut.numbers.upperBound)) + Array(TaskShortcut.numbers)).first { TaskShortcut.numbers.contains($0) && !used.contains($0) }
    }

    /// What is under that number, said so that the user can choose another one.
    func taken(_ number: Int, by other: UUID? = nil) -> String? {
        guard let there = with(number), there.id != other else { return nil }
        return "\(number) is taken by “\(there.brief)”.\(free(after: number).map { " \($0) is free." } ?? "")"
    }

    /// Saving is all it does: nothing starts. A number that is taken by another one is never written over.
    @discardableResult func save(_ shortcut: TaskShortcut) throws -> TaskShortcut {
        var shortcut = shortcut.tidied
        if let old = all.first(where: { $0.id == shortcut.id }), old.message != shortcut.message { shortcut.page = nil }   // that was another chat
        if let problem = shortcut.problem(now: scheduler.hands.now()) { throw ToolError.failed(problem) }
        if let taken = taken(shortcut.number, by: shortcut.id) { throw ToolError.failed(taken) }
        all = (all.filter { $0.id != shortcut.id } + [shortcut]).sorted { $0.number < $1.number }
        return shortcut
    }

    /// The next time this shortcut can go straight to its chat.
    func learn(_ page: String, for id: UUID) {
        guard let i = all.firstIndex(where: { $0.id == id }), all[i].page != page else { return }
        all[i].page = page
    }

    func remove(_ id: UUID) { all.removeAll { $0.id == id } }

    /// For an import and its undo. Nothing starts.
    func replace(with shortcuts: [TaskShortcut]) { all = shortcuts.sorted { $0.number < $1.number } }

    /// A task started from it that isn't over.
    func started(_ shortcut: TaskShortcut) -> ScheduledTask? { scheduler.tasks.first { $0.shortcut == shortcut.id && !$0.state.isOver } }

    // MARK: Starting

    /// The number alone was said or typed, with nothing else going on. One yes, then it waits and does it like any scheduled task, without asking again.
    func start(_ number: Int, said text: String, from phone: UUID?) {
        let session = Session.shared, asked = session.lastRequest, stops = session.stops
        let language = Language.of(text, expecting: phone != nil ? PhoneLink.shared.language : scheduler.language)
        session.phase = .acting(language.isChinese ? "\(number) 号快捷任务" : "Shortcut \(number)")
        Task {
            let outcome = await start(number, language: language, phone: phone)
            guard session.lastRequest == asked, session.stops == stops else { return }   // stopped, or on to something else
            session.phase = .idle
            if let outcome { session.finish(text, outcome.text, spoken: outcome.spoken) }
        }
    }

    /// What to tell the user, or nil if they said something else meanwhile.
    func start(_ number: Int, language: Language, phone: UUID?) async -> (text: String, spoken: Bool)? {
        let zh = language.isChinese, session = Session.shared, asked = session.lastRequest
        guard let shortcut = with(number) else { return (zh ? "没有 \(number) 号快捷任务。" : "There is no shortcut \(number).", true) }
        if let task = started(shortcut) {
            let waits = task.state == .waiting
            return (zh ? "\(number) 号快捷任务已经\(waits ? "在等待" : "在执行")了。" : "Shortcut \(number) is already \(waits ? "waiting" : "running").", true)
        }
        let prepared: ScheduledTask
        do { prepared = try await scheduler.prepared(shortcut.task(now: scheduler.hands.now(), language: language)) } catch {
            return ((zh ? "\(number) 号快捷任务没有开始：" : "Shortcut \(number) didn't start: ") + ((error as? ToolError)?.message ?? error.localizedDescription), true)
        }
        var extra = ""
        if prepared.place == .usage, let goal = prepared.before.flatMap(Double.init).map({ Date(timeIntervalSince1970: $0) }) {
            let time = ScheduledTask.clock(goal, now: scheduler.hands.now(), inChinese: zh)
            extra = goal > prepared.giveUp ? (zh ? " ChatGPT 说用量 \(time) 才重置，那时已经放弃了。" : " ChatGPT says the usage resets at \(time), after it gives up.") : (zh ? " 预计 \(time) 重置。" : " It should reset at \(time).")
        }
        let question = shortcut.readBack(in: language, starting: true, now: scheduler.hands.now()) + extra + (zh ? "要开始吗？" : " Start it?")
        // The user made it, so it is up to them whether it asks. What it buys or deletes counts as that, too.
        let kinds = ConfirmKind.all(claimed: .shortcuts, in: shortcut.action), level = phone != nil && session.isPhoneLocked ? .ask : AppSettings.shared.confirmLevel(for: kinds)
        var isAgreed = level == .never
        // If the answer is a change, Claude hears it and should know what it is about.
        if !isAgreed {
            Agent.shared.note("asked whether to start shortcut \(number): \(question) It starts only with a yes. To start it with a change once, use schedule_task; the shortcut stays as it is unless the user asks to change it")
            isAgreed = await session.confirm(question, kinds: kinds, seconds: level == .ask ? PhoneLink.confirmSeconds : AppSettings.shared.confirmSeconds, takesYes: level == .ask, asTask: true, spoken: question)
        }
        guard isAgreed else {
            return session.lastRequest == asked ? (zh ? "好的，\(number) 号快捷任务没有开始。" : "Okay, shortcut \(number) isn't started.", true) : nil
        }
        // The time to give up counts from the yes.
        let now = scheduler.hands.now()
        guard started(shortcut) == nil, var task = try? shortcut.task(now: now, language: language) else { return (zh ? "\(number) 号快捷任务已经开始了。" : "Shortcut \(number) has started already.", true) }
        (task.before, task.nextLook, task.phone) = (prepared.before, task.condition == nil ? nil : now, phone)
        do { try scheduler.add(task) } catch { return ((zh ? "\(number) 号快捷任务没有开始：" : "Shortcut \(number) didn't start: ") + ((error as? ToolError)?.message ?? error.localizedDescription), true) }
        switch task.trigger {
        case .now: return (zh ? "开始执行 \(number) 号快捷任务。" : "Starting shortcut \(number).", false)   // the task itself comes next, and doesn't wait for a voice
        case .at(let date): return (zh ? "好的，\(number) 号快捷任务定在 \(ScheduledTask.clock(date, now: now, inChinese: true))。" : "Okay, shortcut \(number) is set for \(ScheduledTask.clock(date, now: now)).", true)
        case .condition:
            let until = ScheduledTask.clock(task.giveUp, now: now, inChinese: zh), every = StayAwakeRequest.spoken(task.every ?? 5, inChinese: zh)
            return (zh ? "好的，\(number) 号快捷任务在等待：每 \(every)检查一次，最晚到 \(until)。" : "Okay, shortcut \(number) is waiting: I'll check every \(task.every == 1 ? "minute" : every) until \(until).", true)
        }
    }

    // MARK: By voice, through Claude

    private func ask(_ question: String) async -> Bool {
        await Session.shared.confirm(question, seconds: PhoneLink.confirmSeconds, takesYes: true, asTask: true, spoken: question)
    }

    private func refused() -> ToolResult {
        declined = declined.filter { scheduler.hands.now().timeIntervalSince($0) < 180 } + [scheduler.hands.now()]
        return ToolResult(text: declined.count >= 3 ? "Nothing changed, for the third time. Don't ask again. Tell the user in one sentence that nothing changed, and that they can do it themselves in Settings › Tasks."
            : "Nothing changed: the user didn't say yes. Only if their next message says what to change, call this again with that change; otherwise leave it.", isError: true)
    }

    private func read(_ a: [String: Any], over old: TaskShortcut? = nil, number: Int, language: Language) throws -> TaskShortcut {
        do { return try TaskShortcut.read(a, over: old, number: number, language: language) } catch let missing as ScheduledTask.Missing {
            throw ToolError.failed("Not saved yet. Ask the user with ask_user, in one question: \"\(missing.question)\" Then call this again with everything, using only what they say or agree to.")
        }
    }

    func handle(_ a: [String: Any]) async throws -> ToolResult {
        guard !scheduler.isActing else { throw ToolError.failed("A scheduled task can't use shortcuts.") }
        let language = scheduler.language, zh = language.isChinese, number = Tools.int(a["number"])
        func existing() throws -> TaskShortcut {
            guard let number else { throw ToolError.invalid("Give number.") }
            guard let found = with(number) else { throw ToolError.invalid(all.isEmpty ? "There are no shortcuts." : "There is no shortcut \(number). Used: \(all.map { String($0.number) }.joined(separator: ", ")).") }
            return found
        }
        switch a["action"] as? String {
        case "list":
            return ToolResult(text: all.isEmpty ? "There are no shortcuts." : all.map { "\($0.readBack(in: .en))\(started($0).map { " A task started from it is \($0.state == .waiting ? "waiting" : "running")." } ?? "")" }.joined(separator: "\n"))
        case "show":
            let found = try existing()
            return ToolResult(text: found.readBack(in: language) + (started(found).map { " A task started from it is \($0.state == .waiting ? "waiting" : "running")." } ?? ""))
        case "start":
            let found = try existing()
            guard let outcome = await start(found.number, language: language, phone: PhoneLink.shared.origin) else { return ToolResult(text: "The user said something else meanwhile.", isError: true) }
            return ToolResult(text: "\(outcome.text) Tell the user this in one short sentence.")
        case "save":
            guard let n = number ?? free() else { throw ToolError.failed("All numbers from 10 to 99 are used. Tell the user.") }
            guard TaskShortcut.numbers.contains(n) else { throw ToolError.invalid("number has to be from 10 to 99") }
            let made = try read(a, number: n, language: language), there = with(n)
            if let there, a["replace"] as? Bool != true {
                throw ToolError.failed("Nothing is saved: \(taken(n) ?? "\(n) is taken"). Tell the user what is there, and ask with ask_user whether to use \(free(after: n).map(String.init) ?? "another number") instead, or to replace “\(there.brief)”. Then call this again.")
            }
            let replaces = there.map { zh ? "它会替换原来的 \(n) 号：“\($0.brief)”。" : " It replaces “\($0.brief)”." } ?? ""
            guard await ask(made.readBack(in: language) + replaces + (zh ? "要保存吗？" : " Save it?")) else { return refused() }
            declined = []
            if let there { remove(there.id) }
            do { try save(made) } catch { if let there { all = (all + [there]).sorted { $0.number < $1.number } }; throw error }
            return ToolResult(text: "Saved as shortcut \(n). Saving starts nothing; saying \(n) starts it. Tell the user in one short sentence.")
        case "change":
            let old = try existing(), changed = try read(a, over: old, number: old.number, language: language)
            guard changed.tidied != old else { return ToolResult(text: "That is how it is already. Nothing changed.") }
            guard await ask(changed.readBack(in: language) + (zh ? "要保存吗？" : " Save it?")) else { return refused() }
            declined = []
            try save(changed)
            let keeps = started(old) != nil ? " A task started from it earlier is still \(started(old)?.state == .waiting ? "waiting" : "running") and keeps the version they confirmed then; tell them that the change counts from the next start." : ""
            return ToolResult(text: "Saved.\(keeps) Tell the user in one short sentence.")
        case "move":
            let old = try existing()
            guard let to = Tools.int(a["to"]), TaskShortcut.numbers.contains(to) else { throw ToolError.invalid("to has to be the new number, from 10 to 99") }
            guard to != old.number else { return ToolResult(text: "It is number \(to) already.") }
            if let taken = taken(to) { throw ToolError.failed("Not moved: \(taken) Tell the user, and suggest the free one.") }
            var moved = old
            moved.number = to
            guard await ask((zh ? "把 \(old.number) 号改为 \(to) 号。" : "Shortcut \(old.number) becomes shortcut \(to). ") + moved.readBack(in: language) + (zh ? "要保存吗？" : " Save it?")) else { return refused() }
            declined = []
            try save(moved)
            return ToolResult(text: "Moved to \(to). Tell the user in one short sentence.")
        case "delete":
            let old = try existing()
            guard await ask(zh ? "删除 \(old.number) 号快捷任务：“\(old.brief)”？" : "Delete shortcut \(old.number): “\(old.brief)”?") else { return refused() }
            declined = []
            remove(old.id)
            let goesOn = started(old) != nil ? " A task started from it earlier goes on; it can be cancelled with \(ScheduledTask.manageName)." : ""
            return ToolResult(text: "Deleted.\(goesOn) Tell the user in one short sentence.")
        default: throw ToolError.invalid("action has to be save, change, move, delete, show, list or start")
        }
    }
}

// MARK: From Claude

extension TaskShortcut {
    static let toolName = "task_shortcuts"

    @MainActor static let definition: [String: Any] = tool(toolName,
        "The user's shortcuts: saved tasks under a number from 10 to 99, which they start by saying or typing just that number (you aren't needed for that). "
        + "For \"make shortcut 27: when …, do …\", \"change shortcut 27 to check every 10 minutes\", \"move shortcut 27 to 31\", \"what is shortcut 27?\", \"what shortcuts do I have?\", \"delete shortcut 27\" and \"start shortcut 27\". "
        + "Saving starts nothing. If something is missing, you are told what to ask. The user hears it read back and has to say yes before anything is saved, changed, moved or deleted.", [
            "action": prop("string", "save (a new one), change, move, delete, show, list or start"),
            "number": prop("integer", "its number. For save leave it out if the user gave none: a free one is suggested to them"),
            "to": prop("integer", "for move: the new number"),
            "replace": prop("boolean", "for save: true only if the user, told what that number holds, said to replace it"),
            "right_away": prop("boolean", "true if it is to be done as soon as it is started"),
            "at": prop("string", "a time of day, HH:MM, 24 hours: each start waits for the next such time, once"),
            "condition": prop("string", "what has to be true, e.g. 'my GPT usage has reset'. Complete, so it makes sense on its own"),
            "then": prop("string", "what to do, in one short sentence that is clear on its own later. With message, don't repeat its words or the chat here"),
            "check_minutes": prop("number", "how often to check a condition. Only what the user said or agreed to"),
            "give_up_minutes": prop("number", "how long it may go on: for a condition from the start, for a set time after that time. Not for right away. Only what the user said or agreed to"),
            "look_in": prop("string", "where a condition can be seen: 'chatgpt usage' for the limit of ChatGPT or Codex, an app's name, or a folder's path"),
            "page_url": prop("string", "for a condition on a web page: its address. It has to be open in a tab"),
            "reload": prop("boolean", "true to load that page again for every check"),
            "message": prop("string", "if it is to send a message: its exact words, so it can be sent without asking again"),
            "message_app": prop("string", "the app the message is sent in"),
            "message_chat": prop("string", "the exact name of the chat or person as shown in that app; for a new, empty one: New chat"),
            "keep_awake": prop("boolean", "false only if the user doesn't want the Mac to stay awake until it is done"),
        ], required: ["action"])

    /// Puts what Claude passed on over `old`, or makes a new one. Only what is named changes.
    @MainActor static func read(_ a: [String: Any], over old: TaskShortcut? = nil, number: Int, language: Language) throws -> TaskShortcut {
        func text(_ key: String) -> String? { (a[key] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } }
        func minutes(_ key: String) throws -> Int? {
            guard let raw = a[key], !(raw is NSNull) else { return nil }
            guard let value = Tools.double(raw), value > 0, value <= ScheduledTask.longest / 60 else { throw ToolError.invalid("\(key) has to be a number of minutes, up to a week") }
            return max(1, Int(value.rounded()))
        }
        let zh = language.isChinese
        var when = old?.when
        if a["right_away"] as? Bool == true { when = .now } else if let time = text("at") {
            let parts = time.split(separator: ":").map { Int($0) }
            guard parts.count == 2, let hour = parts[0], let minute = parts[1], (0...23).contains(hour), (0...59).contains(minute) else { throw ToolError.invalid("at has to be HH:MM") }
            when = .at(hour: hour, minute: minute)
        } else if let condition = text("condition") { when = .condition(condition) }
        guard let when else { throw ScheduledTask.Missing(question: zh ? "什么时候做：马上、在某个时间，还是等某件事发生之后？" : "When should it be done: right away, at a set time, or when something happens?") }
        guard let action = text("then") ?? old?.action else { throw ScheduledTask.Missing(question: zh ? "到时要做什么？" : "What should I do then?") }
        func kind(_ when: When) -> Int { switch when { case .now: 0; case .at: 1; case .condition: 2 } }
        let sameKind = old.map { kind($0.when) == kind(when) } ?? false
        let every = try minutes("check_minutes") ?? (sameKind ? old?.every : nil), giveUp = try minutes("give_up_minutes") ?? (sameKind ? old?.giveUpMinutes : nil)
        switch when {
        case .condition:
            switch (every, giveUp) {
            case (nil, nil): throw ScheduledTask.Missing(question: zh ? "多久检查一次？最多等多久？我建议每 5 分钟检查一次，等 2 小时。" : "How often should I check, and when should I give up? I suggest every 5 minutes, for 2 hours.")
            case (nil, _): throw ScheduledTask.Missing(question: zh ? "多久检查一次？我建议每 5 分钟。" : "How often should I check? I suggest every 5 minutes.")
            case (_, nil): throw ScheduledTask.Missing(question: zh ? "最多等多久？我建议 2 小时。" : "When should I give up? I suggest after 2 hours.")
            default: break
            }
        case .at: if giveUp == nil { throw ScheduledTask.Missing(question: zh ? "如果到时 Mac 没准备好，最多再试多久？我建议 1 小时。" : "If your Mac isn't ready then, how long may I still try? I suggest 1 hour.") }
        case .now: break
        }

        var shortcut = old ?? TaskShortcut(number: number, when: when, action: action)
        (shortcut.number, shortcut.when, shortcut.action, shortcut.every, shortcut.giveUpMinutes) = (number, when, action, every, giveUp)
        if let url = text("page_url") {
            guard let address = URL(string: url), ["http", "https"].contains(address.scheme?.lowercased() ?? ""), address.host() != nil else { throw ToolError.invalid("page_url has to be an http(s) address") }
            shortcut.place = .page(url, reload: a["reload"] as? Bool == true)
        } else if let place = text("look_in") { shortcut.place = Place(place) }
        if case .condition = when, shortcut.place == nil { throw ToolError.invalid("Give look_in or page_url: where the condition can be seen. If you don't know, ask the user.") }
        if let words = text("message") ?? old?.message?.text {
            // A new instruction without its message would send the old one.
            if text("then") != nil, text("message") == nil, old?.message != nil { throw ToolError.invalid("Give message, message_app and message_chat too, as they belong to then.") }
            guard let app = text("message_app") ?? old?.message?.app, let chat = text("message_chat") ?? old?.message?.chat else {
                throw ToolError.invalid("Give message_app and message_chat too. If you can't tell which chat, ask the user.")
            }
            shortcut.message = ScheduledTask.Message(text: words, app: app, chat: chat)
        }
        if let awake = a["keep_awake"] as? Bool { shortcut.keepsAwake = awake }
        shortcut = shortcut.tidied
        if let problem = shortcut.problem() { throw ToolError.invalid(problem) }
        return shortcut
    }
}
