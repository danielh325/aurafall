import Foundation

/// "When my GPT usage has reset, send this. Check every 5 minutes, give up after 2 hours." Done once.
struct ScheduledTask: Codable, Equatable, Identifiable {
    /// `now` is as soon as the Mac is free, for a shortcut the user has just started.
    enum Trigger: Codable, Equatable { case at(Date), condition(String), now }
    enum State: String, Codable {
        case waiting, acting
        case following   // Jarvis's part is done, but an agent it asked is still working
        case done, expired, failed, stopped
        var isOver: Bool { ![.waiting, .acting, .following].contains(self) }
    }
    /// A message the user has agreed to when making the task, so nobody has to say yes when it is sent. Only these words, only there, only once.
    struct Message: Codable, Equatable {
        var text: String, app: String
        /// The chat or person, as its name is shown in the app.
        var chat: String
        /// Every new chat is called that, so there it counts that nothing has been said in it.
        var isForNewChat: Bool { ["new chat", "a new chat", "new conversation", "a new conversation", "新聊天", "新对话", "新的聊天", "新的对话"].contains(chat.lowercased()) }
    }

    var id: Int
    var trigger: Trigger
    /// What to do, in the user's words.
    var action: String
    /// Minutes between looks. Nothing to look at if it has a set time.
    var every: Int?
    var giveUp: Date
    var place: Place?
    var message: Message?
    var keepsAwake = true
    var phone: UUID?
    var language = Language.en
    /// The shortcut it was started from, if any.
    var shortcut: UUID?
    /// Where its message goes on a website, once that is known. See `DirectMessage`.
    var page: String?

    var state = State.waiting
    var made = Date()
    /// What there was to see when the task was made: without it, "has reset" can't be told from "was never used".
    var before: String?
    var nextLook: Date?, lastLook: Date?
    /// What the last look showed, or why it couldn't look.
    var seen: String?, problem: String?
    var result: String?, ended: Date?

    static let everyLimit = 1...720, longest: TimeInterval = 7 * 86400, textLimit = 1000

    var condition: String? { if case .condition(let text) = trigger { text } else { nil } }
    var at: Date? { if case .at(let date) = trigger { date } else { nil } }

    /// Why this can't be started, or nil. The voice and the settings page go by the same rules.
    func problem(now: Date) -> String? {
        func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if isBlank(action) { return "Say what to do." }
        if action.count > Self.textLimit || (condition?.count ?? 0) > Self.textLimit { return "That is too long." }
        switch trigger {
        case .condition(let text):
            if isBlank(text) { return "Say when to do it." }
            guard let every, Self.everyLimit.contains(every) else { return "Choose how often to check, from 1 minute to 12 hours." }
            if place == nil { return "Choose where to look." }
        case .at(let date):
            if date <= now { return "That time is over." }
            if giveUp <= date { return "Giving up has to come after the set time." }
        case .now: break
        }
        if giveUp <= now { return "The time to give up is over." }
        if giveUp > now + Self.longest { return "That is more than a week away." }
        if let message, isBlank(message.text) || isBlank(message.app) || isBlank(message.chat) { return "A message needs its words, the app and the chat." }
        return nil
    }

    // MARK: In words

    /// All of it, as the user hears it before saying yes.
    func readBack(now: Date = Date()) -> String {
        let zh = language.isChinese, until = Self.clock(giveUp, now: now, inChinese: zh)
        var parts: [String]
        switch trigger {
        case .condition(let text):
            let every = every ?? 0, look = place.map { [$0.readBack(inChinese: zh)] } ?? []
            parts = zh ? ["当：\(text)", "就：\(action)"] + look + ["每 \(StayAwakeRequest.spoken(every, inChinese: true))检查一次", "最晚到：\(until)"]
                : ["When: \(text)", "Then: \(action)"] + look + ["Check: every \(every == 1 ? "minute" : StayAwakeRequest.spoken(every, inChinese: false))", "Give up: \(until)"]
        case .at(let date):
            let time = Self.clock(date, now: now, inChinese: zh)
            parts = zh ? ["时间：\(time)", "做：\(action)", "如果当时不行，最晚到：\(until)"] : ["When: \(time)", "Then: \(action)", "Give up: \(until)"]
        case .now:
            parts = zh ? ["现在就做：\(action)"] : ["When: right away", "Then: \(action)"]
        }
        if let message {
            parts.append(zh ? "到时不再询问，直接在 \(message.app) 的\(message.isForNewChat ? "新聊天" : "“\(message.chat)”")里发送：“\(message.text)”" : "I'll send “\(message.text)” \(message.isForNewChat ? "in a new chat" : "to “\(message.chat)”") in \(message.app) without asking again")
        } else { parts.append(zh ? "到时不再询问" : "I won't ask again") }
        if keepsAwake { parts.append(zh ? "在此之前 Mac 保持唤醒" : "Your Mac stays awake until then") }
        return parts.map { part in part.last.map { ".!?。！？".contains($0) } == true ? part : part + (zh ? "。" : ".") }.joined(separator: zh ? "" : " ")
    }

    var brief: String { AgentAlert.brief(action) }

    /// "17:40", "tomorrow 09:00" or "Fri 1 Jan 09:00".
    static func clock(_ date: Date, now: Date = Date(), inChinese: Bool = false, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date), time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        if days == 0 { return time }
        if days == 1 { return (inChinese ? "明天 " : "tomorrow ") + time }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Locale(identifier: inChinese ? "zh_CN" : "en_US"))) + " " + time
    }

    // MARK: Times

    /// "23:30" is the next time it is that late; `day` can be today, tomorrow, a weekday or 2026-12-31.
    static func date(_ time: String, day: String? = nil, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        let parts = time.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 2, let hour = parts[0], let minute = parts[1], (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        func on(_ date: Date) -> Date? { calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date) }
        let today = calendar.startOfDay(for: now)
        func after(_ days: Int) -> Date? { calendar.date(byAdding: .day, value: days, to: today).flatMap(on) }
        guard let day = day?.lowercased().trimmingCharacters(in: .whitespaces), !day.isEmpty else {
            return after(0).flatMap { $0 > now ? $0 : after(1) }
        }
        if day == "today" { return after(0) }
        if day == "tomorrow" { return after(1) }
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if let wanted = names.firstIndex(where: { day.count >= 3 && $0.hasPrefix(day) }) {
            let ahead = (wanted + 1 - calendar.component(.weekday, from: now) + 7) % 7
            return after(ahead).flatMap { $0 > now ? $0 : after(7) }
        }
        let numbers = day.split(separator: "-").compactMap { Int($0) }
        guard numbers.count == 3, let date = calendar.date(from: DateComponents(year: numbers[0], month: numbers[1], day: numbers[2])),
              calendar.dateComponents([.year, .month, .day], from: date) == DateComponents(year: numbers[0], month: numbers[1], day: numbers[2]) else { return nil }
        return on(date)
    }
}

// MARK: From Claude

extension ScheduledTask {
    static let toolName = "schedule_task", manageName = "scheduled_tasks"

    private static let fields: [String: [String: Any]] = [
        "condition": prop("string", "what has to be true, e.g. 'my GPT usage has reset'. Complete, so it makes sense on its own. Or give at"),
        "at": prop("string", "a set time instead of a condition: HH:MM, 24 hours"),
        "day": prop("string", "with at, if not the next time it is that late: today, tomorrow, a weekday or YYYY-MM-DD"),
        "in_minutes": prop("number", "instead of at: this long from now"),
        "then": prop("string", "what to do, in one short sentence that is clear on its own later. With message, don't repeat its words or the chat here"),
        "check_minutes": prop("number", "how often to check a condition. Only what the user said or agreed to"),
        "give_up_minutes": prop("number", "how long from now to go on, or with at how long after that time. Only what the user said or agreed to"),
        "give_up_at": prop("string", "instead of give_up_minutes: HH:MM"),
        "look_in": prop("string", "where a condition can be seen: 'chatgpt usage' for the limit of ChatGPT or Codex, an app's name, or a folder's path for files and downloads"),
        "page_url": prop("string", "for a condition on a web page: its address. It has to be open in a tab"),
        "reload": prop("boolean", "true to load that page again for every check, if it doesn't change by itself"),
        "message": prop("string", "if it is to send a message: its exact words, so it can be sent without asking again"),
        "message_app": prop("string", "the app the message is sent in"),
        "message_chat": prop("string", "the exact name of the chat or person as shown in that app. If the user means the open chat, read its name from the screen; for a new, empty one: New chat"),
        "keep_awake": prop("boolean", "false only if the user doesn't want the Mac to stay awake until then"),
    ]

    @MainActor static let tools: [[String: Any]] = [
        tool(toolName, "Do something later, once: at a set time, or when a condition is met (\"when X happens, do Y\", \"at 11 tonight\", \"check if …, and if so …\"). Don't wait or check yourself. "
            + "If the user didn't say how often to check or when to give up, leave that out: you are told what to ask. The user hears all of it and has to say yes before it starts.", fields, required: ["then"]),
        tool(manageName, "See, change or cancel what the user has scheduled: \"what are you waiting for?\", \"give it another hour\", \"cancel the GPT task\".", fields.merging([
            "action": prop("string", "list, change, cancel or run_now"),
            "number": prop("integer", "the task's number from list; not needed if there is only one"),
        ]) { $1 }, required: ["action"]),
    ]

    /// Something the user has to be asked first.
    struct Missing: Error { let question: String }

    /// Puts what Claude passed on over `old`, or makes a new one.
    @MainActor static func read(_ a: [String: Any], over old: ScheduledTask? = nil, language: Language, now: Date = Date()) throws -> ScheduledTask {
        func text(_ key: String) -> String? { (a[key] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } }
        func number(_ key: String) throws -> Double? {
            guard let raw = a[key], !(raw is NSNull) else { return nil }
            guard let value = Tools.double(raw), value > 0, value <= longest / 60 else { throw ToolError.invalid("\(key) has to be a number of minutes, up to a week") }
            return value
        }
        let zh = language.isChinese
        var trigger = old?.trigger
        if let time = text("at") {
            guard let date = date(time, day: text("day"), now: now) else { throw ToolError.invalid("at has to be HH:MM, and day today, tomorrow, a weekday or YYYY-MM-DD. It is \(clock(now, now: now)) on \(now.formatted(.iso8601.year().month().day())) now.") }
            trigger = .at(date)
        } else if let minutes = try number("in_minutes") { trigger = .at(now + minutes * 60) } else if let condition = text("condition") { trigger = .condition(condition) }
        guard let trigger else { throw Missing(question: zh ? "什么时候做？" : "When should I do it?") }
        guard let action = text("then") ?? old?.action else { throw Missing(question: zh ? "到时要做什么？" : "What should I do then?") }

        let every = try number("check_minutes").map { max(1, Int($0.rounded())) } ?? old?.every
        let start = if case .at(let date) = trigger { date } else { now }
        var giveUp = try number("give_up_minutes").map { start + $0 * 60 }
        if giveUp == nil, let time = text("give_up_at") {
            guard let date = date(time, now: start) else { throw ToolError.invalid("give_up_at has to be HH:MM") }
            giveUp = date
        }
        // A new time moves the end along; the user chose how long, not until when.
        if giveUp == nil, let old, let oldAt = old.at, case .at(let date) = trigger { giveUp = date + old.giveUp.timeIntervalSince(oldAt) }
        giveUp = giveUp ?? old?.giveUp

        if case .condition = trigger {
            switch (every, giveUp) {
            case (nil, nil): throw Missing(question: zh ? "多久检查一次？最晚等到什么时候？我建议每 5 分钟检查一次，等 2 小时。" : "How often should I check, and when should I give up? I suggest every 5 minutes, for 2 hours.")
            case (nil, _): throw Missing(question: zh ? "多久检查一次？我建议每 5 分钟。" : "How often should I check? I suggest every 5 minutes.")
            case (_, nil): throw Missing(question: zh ? "最晚等到什么时候？我建议 2 小时。" : "When should I give up? I suggest after 2 hours.")
            default: break
            }
        } else if giveUp == nil {
            throw Missing(question: zh ? "如果到时 Mac 没准备好，最晚等多久？我建议 1 小时。" : "If your Mac isn't ready then, how long may I still try? I suggest 1 hour.")
        }

        var task = old ?? ScheduledTask(id: 0, trigger: trigger, action: action, giveUp: now)
        (task.trigger, task.action, task.giveUp, task.language) = (trigger, action, giveUp!, language)
        task.every = task.condition == nil ? nil : every
        if let url = text("page_url") {
            guard let address = URL(string: url), ["http", "https"].contains(address.scheme?.lowercased() ?? ""), address.host() != nil else { throw ToolError.invalid("page_url has to be an http(s) address") }
            task.place = .page(url, reload: a["reload"] as? Bool == true)
        } else if let place = text("look_in") { task.place = Place(place) }
        if task.condition == nil { task.place = nil } else if task.place == nil { throw ToolError.invalid("Give look_in or page_url: where the condition can be seen. If you don't know, ask the user.") }
        if let words = text("message") ?? old?.message?.text {
            // A new instruction without its message would send the old one.
            if text("then") != nil, text("message") == nil, old?.message != nil { throw ToolError.invalid("Give message, message_app and message_chat too, as they belong to then.") }
            guard let app = text("message_app") ?? old?.message?.app, let chat = text("message_chat") ?? old?.message?.chat else {
                throw ToolError.invalid("Give message_app and message_chat too. If you can't tell which chat, ask the user.")
            }
            task.message = Message(text: words, app: app, chat: chat)
        }
        if let awake = a["keep_awake"] as? Bool { task.keepsAwake = awake }
        if let problem = task.problem(now: now) { throw ToolError.invalid(problem) }
        return task
    }
}

// MARK: The answer to it

/// What people say when a task has been read back to them: "Yes, go ahead, set it up" as well as a bare "yes". It is one question with one meaning,
/// and nothing has been done yet, so it takes more than the yes to a step of a request. A yes that comes with a change is a change.
enum TaskAnswer: Equatable {
    case yes, no, change
    /// Neither, like "What?" or a noise heard as "Okay": the question stays.
    case unclear

    @MainActor static func read(_ text: String) -> TaskAnswer {
        let answer = meaning(of: text)
        // "Are you sure?" and "Will it do it while I'm asleep?" have the words of a yes in them, but they want an answer first.
        return answer == .yes && isQuestion(text) ? .change : answer
    }

    static func isQuestion(_ text: String) -> Bool {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return said.hasSuffix("?") || said.hasSuffix("？") || said.last(where: { !$0.isPunctuation }) == "吗"
            || said.range(of: #"^(?:are|is|will|does|can|could|would|should|how|why|when|which|where|who)\b(?!['’])"#, options: .regularExpression) != nil   // heard without punctuation; "can't hurt" asks nothing
    }

    @MainActor private static func meaning(of text: String) -> TaskAnswer {
        if PhoneLink.isYes(text) { return .yes }
        if PhoneLink.isNo(text) { return .no }
        let words = text.lowercased().replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
        if text.unicodeScalars.contains(where: { $0.properties.isIdeographic }) { return chinese(text.filter { !$0.isPunctuation && !$0.isWhitespace }) }
        let line = " " + words.joined(separator: " ") + " "
        func has(_ phrases: [String]) -> Bool { phrases.contains { line.contains(" \($0) ") } }
        let refuses = has(noes), changes = has(changing) || words.contains { $0.contains(where: \.isNumber) }
        if changes { return .change }
        if has(yeses) { return refuses ? .change : words.count <= 20 ? .yes : .change }
        if refuses { return words.count <= 5 ? .no : .change }
        return words.count <= 3 ? .unclear : .change
    }

    private static let yeses = ["yes", "yeah", "yep", "yup", "yea", "sure", "absolutely", "definitely", "confirm", "confirmed", "correct", "approve", "approved", "agreed", "go ahead", "do it", "set it up", "start it", "sounds good", "looks good", "that's right", "that is right"]
    private static let noes = ["no", "nope", "nah", "not", "don't", "do not", "never", "cancel", "stop", "forget it", "never mind", "nevermind"]
    private static let changing = ["but", "instead", "change", "actually", "except", "only", "rather", "make it", "until", "every", "later", "earlier", "longer", "shorter", "different", "wrong", "if", "unless", "hour", "hours", "minute", "minutes", "half",
                                   "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "fifteen", "twenty", "thirty", "forty", "sixty"]

    private static func chinese(_ text: String) -> TaskAnswer {
        func has(_ parts: [String]) -> Bool { parts.contains { text.contains($0) } }
        if has(["改", "换", "但是", "不过", "小时", "分钟", "点钟", "如果", "而是", "再等"]) || text.contains(where: \.isNumber) { return .change }
        if has(["不", "别", "取消", "算了"]) { return has(["没问题"]) || text.count > 6 ? .change : .no }
        if has(["是的", "可以", "好的", "好啊", "确认", "同意", "继续", "没问题", "对的", "行吧", "就这样", "开始吧"]) { return text.count <= 16 ? .yes : .change }
        return text.count <= 3 ? .unclear : .change
    }
}
