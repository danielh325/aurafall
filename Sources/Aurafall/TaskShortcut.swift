import Foundation

/// A task saved under a number from 10 to 99. Saying or typing the number starts it, after one yes, as a scheduled task like any other.
/// Saving one starts nothing.
struct TaskShortcut: Codable, Equatable, Identifiable {
    enum When: Codable, Equatable {
        case now
        /// The next time it is that late, once for each start.
        case at(hour: Int, minute: Int)
        case condition(String)
    }

    /// Stays the same when the number changes, so a task started from it is still known as its own.
    var id = UUID()
    var number: Int
    var when: When
    /// What to do, in the user's words.
    var action: String
    /// Minutes between looks, only for a condition.
    var every: Int?
    /// How long it may go on: for a condition from the yes, for a set time after that time. Nothing for right away.
    var giveUpMinutes: Int?
    var place: Place?
    var message: ScheduledTask.Message?
    var keepsAwake = true
    /// The chat's page on a website, found the first time its message was sent. See `DirectMessage`.
    var page: String?

    static let numbers = 10...99
    /// Right away still waits for a Mac that is free and unlocked, but not for long.
    static let rightAwayLimit: TimeInterval = 15 * 60

    var brief: String { AgentAlert.brief(action) }

    /// Without what doesn't belong to its kind of When.
    var tidied: TaskShortcut {
        var tidy = self
        tidy.action = action.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .condition(let text) = when { tidy.when = .condition(text.trimmingCharacters(in: .whitespacesAndNewlines)) } else { (tidy.every, tidy.place) = (nil, nil) }
        if when == .now { tidy.giveUpMinutes = nil }
        return tidy
    }

    /// The task one start makes. The time to give up counts from `now`, which is when the user said yes.
    func task(now: Date = Date(), language: Language = .en, calendar: Calendar = .current) throws -> ScheduledTask {
        let span = Double(giveUpMinutes ?? 0) * 60
        var task: ScheduledTask
        switch when {
        case .now:
            task = ScheduledTask(id: 0, trigger: .now, action: action, giveUp: now + Self.rightAwayLimit)
        case .at(let hour, let minute):
            guard let date = ScheduledTask.date(String(format: "%02d:%02d", hour, minute), now: now, calendar: calendar) else { throw ToolError.invalid("That isn't a time of day.") }
            task = ScheduledTask(id: 0, trigger: .at(date), action: action, giveUp: date + span)
        case .condition(let text):
            task = ScheduledTask(id: 0, trigger: .condition(text), action: action, every: every, giveUp: now + span, place: place)
        }
        (task.message, task.keepsAwake, task.language, task.shortcut, task.page, task.made) = (message, keepsAwake, language, id, page, now)
        return task
    }

    /// Why this can't be saved, or nil. The voice and the settings page go by the same rules.
    func problem(now: Date = Date()) -> String? {
        guard Self.numbers.contains(number) else { return "A shortcut's number is from 10 to 99." }
        switch when {
        case .now: break
        case .at(let hour, let minute):
            guard (0...23).contains(hour), (0...59).contains(minute) else { return "That isn't a time of day." }
            if giveUpMinutes == nil { return "Choose how long it may still try." }
        case .condition: if giveUpMinutes == nil { return "Choose when to give up." }
        }
        if let span = giveUpMinutes, span < 1 || Double(span) * 60 > ScheduledTask.longest { return "Giving up has to be from 1 minute to a week." }
        do { return try task(now: now).problem(now: now) } catch { return (error as? ToolError)?.message ?? error.localizedDescription }
    }

    // MARK: In words

    /// All of it, as the user hears it before saying yes to saving it, or to starting it then.
    func readBack(in language: Language, starting: Bool = false, now: Date = Date()) -> String {
        let zh = language.isChinese
        func spoken(_ minutes: Int) -> String { StayAwakeRequest.spoken(minutes, inChinese: zh) }
        let span = giveUpMinutes.map(spoken) ?? ""
        var parts = [zh ? "\(number) 号快捷任务" : "Shortcut \(number)"]
        switch when {
        case .now:
            parts += zh ? ["马上做：\(action)"] : ["When: right away", "Then: \(action)"]
        case .at(let hour, let minute):
            let time = String(format: "%02d:%02d", hour, minute)
            let next = starting ? (try? task(now: now).at).map { ScheduledTask.clock($0, now: now, inChinese: zh) } ?? time : time
            parts += zh ? ["时间：\(starting ? next : "每次开始后的下一个 \(time)")", "做：\(action)", "如果当时不行，之后最多再试 \(span)"]
                : ["When: \(starting ? next : "at \(time), the next time it comes")", "Then: \(action)", "Give up: \(span) after that"]
        case .condition(let text):
            let every = every ?? 0, look = place.map { [$0.readBack(inChinese: zh)] } ?? []
            parts += zh ? ["当：\(text)", "就：\(action)"] + look + ["每 \(spoken(every))检查一次", "最多等 \(span)"]
                : ["When: \(text)", "Then: \(action)"] + look + ["Check: every \(every == 1 ? "minute" : spoken(every))", "Give up: after \(span)"]
        }
        if let message {
            let chat = message.isForNewChat ? (zh ? "新聊天" : "in a new chat") : (zh ? "“\(message.chat)”" : "to “\(message.chat)”")
            if starting { parts.append(zh ? "到时不再询问，直接在 \(message.app) 的\(chat)里发送：“\(message.text)”" : "I'll send “\(message.text)” \(chat) in \(message.app) without asking again") }
            else { parts.append(zh ? "会在 \(message.app) 的\(chat)里发送：“\(message.text)”" : "It sends “\(message.text)” \(chat) in \(message.app)") }
        } else if starting { parts.append(zh ? "到时不再询问" : "I won't ask again") }
        if keepsAwake, when != .now { parts.append(zh ? "在此之前 Mac 保持唤醒" : "Your Mac stays awake until then") }
        return parts.map { part in part.last.map { ".!?。！？".contains($0) } == true ? part : part + (zh ? "。" : ".") }.joined(separator: zh ? "" : " ")
    }

    /// One line for the settings page.
    var summary: String {
        let span = giveUpMinutes.map { StayAwakeRequest.spoken($0, inChinese: false) }
        switch when {
        case .now: return "Right away"
        case .at(let hour, let minute): return [String(format: "At %02d:%02d, the next time it comes", hour, minute), span.map { "tries for \($0) more" }].compactMap { $0 }.joined(separator: " · ")
        case .condition(let text):
            let every = every.map { $0 == 1 ? "every minute" : "every \(StayAwakeRequest.spoken($0, inChinese: false))" }
            return ["When \(text)", every.map { $0 + (place.map { " in \($0.name)" } ?? "") }, span.map { "gives up after \($0)" }].compactMap { $0 }.joined(separator: " · ")
        }
    }

    // MARK: The number alone

    /// The shortcut's number, if it is all that was said or typed: "27", "shortcut 27 please", "twenty-seven", "two seven", "二十七", "快捷任务二十七号".
    /// "Set the volume to 27" isn't one, nor is a number outside 10 to 99.
    static func number(in text: String) -> Int? {
        let text = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        guard text.range(of: #"\d[.,:]\d"#, options: .regularExpression) == nil else { return nil }   // 2.7 or 2:30
        let number = text.unicodeScalars.contains(where: { $0.properties.isIdeographic }) ? chinese(text) : english(text)
        return number.flatMap { numbers.contains($0) ? $0 : nil }
    }

    private static func english(_ text: String) -> Int? {
        var words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        while let first = words.first, ["ok", "okay", "please", "hey", "um", "uh", "so"].contains(first) { words.removeFirst() }
        while let last = words.last, ["please", "now", "thanks"].contains(last) || words.suffix(2) == ["thank", "you"] { words.removeLast(last == "you" ? 2 : 1) }
        if words.count > 1, ["start", "run", "do"].contains(words[0]), words[1] == "shortcut" { words.removeFirst() }
        if words.first == "shortcut" { words.removeFirst() }
        if words.first == "number" { words.removeFirst() }
        let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
        let teens = ["ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
        func digit(_ word: String) -> Int? { ones.firstIndex(of: word) ?? (word.count == 1 ? Int(word) : nil) }
        switch words.count {
        case 1:
            let word = words[0]
            if word.allSatisfy(\.isASCII), word.allSatisfy(\.isNumber) { return word.count == 2 ? Int(word) : nil }
            return teens.firstIndex(of: word).map { 10 + $0 } ?? tens.firstIndex(of: word).flatMap { $0 >= 2 ? $0 * 10 : nil }
        case 2:
            if let ten = tens.firstIndex(of: words[0]), ten >= 2, let one = ones.firstIndex(of: words[1]), one > 0 { return ten * 10 + one }   // twenty seven
            if let first = digit(words[0]), first > 0, let second = digit(words[1]) { return first * 10 + second }   // two seven
            return nil
        default: return nil
        }
    }

    private static func chinese(_ text: String) -> Int? {
        var rest = text.filter { !$0.isPunctuation && !$0.isWhitespace && !$0.isSymbol }
        func drop(prefix options: [String]) -> Bool {
            guard let found = options.first(where: { rest.hasPrefix($0) }) else { return false }
            rest.removeFirst(found.count)
            return true
        }
        _ = drop(prefix: ["请", "麻烦"])
        for end in ["谢谢", "吧", "啊", "呀"] where rest.hasSuffix(end) { rest.removeLast(end.count) }
        let names = ["快捷任务", "快捷方式", "快捷指令", "快捷", "捷径"]
        if let verb = ["运行", "开始", "执行", "启动"].first(where: { rest.hasPrefix($0) }), names.contains(where: { rest.dropFirst(verb.count).hasPrefix($0) }) { rest.removeFirst(verb.count) }
        _ = drop(prefix: names)
        _ = drop(prefix: ["第"])
        if rest.hasSuffix("号") { rest.removeLast() }
        if rest.count == 2, rest.allSatisfy({ $0.isASCII && $0.isNumber }) { return Int(rest) }
        let digits: [Character: Int] = ["〇": 0, "零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        let chars = Array(rest)
        func one(_ c: Character) -> Int? { digits[c] }
        switch chars.count {
        case 1: return ["十": 10, "廿": 20, "卅": 30][chars[0]]
        case 2:
            if chars[0] == "十", let o = one(chars[1]), o > 0 { return 10 + o }   // 十四
            if let t = one(chars[0]), t > 1, chars[1] == "十" { return t * 10 }   // 四十
            if let base = ["廿": 20, "卅": 30][chars[0]], let o = one(chars[1]), o > 0 { return base + o }   // 廿七
            if let t = one(chars[0]), t > 0, let o = one(chars[1]) { return t * 10 + o }   // 二七
            return nil
        case 3:
            if let t = one(chars[0]), t > 1, chars[1] == "十", let o = one(chars[2]), o > 0 { return t * 10 + o }   // 二十七
            return nil
        default: return nil
        }
    }
}
