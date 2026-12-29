import Foundation

/// "Keep my Mac awake for two hours", in English or Chinese. Only whole requests of that kind, so "keep it awake until the download is done" goes to Claude.
struct StayAwakeRequest: Equatable {
    enum Kind: Equatable { case on, away, more, off }
    var kind: Kind
    /// As said; nil if no time was.
    var minutes: Int?
    var hasNoLimit = false, withLidClosed: Bool?, blackScreen: Bool?
    var inChinese = false

    static let longest = 7 * 24 * 60

    static func parse(_ text: String) -> StayAwakeRequest? {
        var s = text.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?。！？")))
        guard s.count < 120 else { return nil }
        let isChinese = s.unicodeScalars.contains { $0.properties.isIdeographic }
        var found = StayAwakeRequest(kind: .on, inChinese: isChinese)
        /// Takes a part out of the sentence, so what is left can be compared as a whole.
        func take(_ pattern: String) -> Bool {
            guard let range = s.range(of: pattern, options: .regularExpression) else { return false }
            s.replaceSubrange(range, with: " ")
            return true
        }
        if take(#"[\s,]*(?:with|and) (?:the |a )?black(?:ed out)? screen|[，,]?\s*(?:并|同时)?(?:黑屏|屏幕变黑)"#) { found.blackScreen = true }
        if take(#"[\s,]*(?:even )?(?:with|when|while|if) (?:the |my |i )?(?:lid(?: is)? (?:closed|shut|down)|close the lid)|[，,]?\s*(?:即使|就算)?(?:合上?盖子?|盖上盖子|合盖)(?:的时候|时|后|也)*"#) { found.withLidClosed = true }
        if take(#"[\s,]*(?:with(?:out| no) (?:a |any )?(?:time )?limit|indefinitely|forever|until i (?:say stop|turn it off))|[，,]?\s*(?:不限时间?|一直)"#) { found.hasNoLimit = true }
        if let range = s.range(of: length, options: .regularExpression) {
            guard let minutes = minutes(String(s[range])), (1...longest).contains(minutes) else { return nil }
            found.minutes = minutes
            s.replaceSubrange(range, with: " ")
        }
        s = s.replacingOccurrences(of: #"[\s,，]+"#, with: isChinese ? "" : " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        let mac = #"(?:(?:my|the|this) )?(?:mac(?:book)?(?: air| pro)?|computer|laptop|screen|display)"#
        func says(_ pattern: String) -> Bool { s.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil }
        let kinds: [(Kind, String)] = [
            (.off, "stop keeping \(mac) awake|(?:turn|switch) off stay awake|(?:turn|switch) stay awake off|(?:let|allow) \(mac) (?:go to )?sleep(?: again| normally)?|you can (?:let \(mac) )?sleep now"
                + "|(?:停止|取消|关闭|关掉|不用|不要再)(?:让(?:电脑|mac|屏幕))?(?:保持)?(?:唤醒|常亮|清醒)(?:模式)?了?|(?:可以)?让(?:电脑|mac)(?:正常)?(?:睡眠|休眠|睡觉)(?:了|吧)?"),
            (.off, "(?:turn|switch) off away mode|(?:turn|switch) away mode off|关闭离开模式|关掉离开模式"),
            (.away, "(?:turn|switch) on away mode|(?:turn|switch) away mode on|(?:打开|开启)离开模式"),
            (.more, "(?:stay|keep (?:\(mac)|it)) awake (?:a bit |a little )?(?:longer|more)|add(?: more)? to stay awake|(?:再)?(?:多|延长)(?:保持)?唤醒"),
            (.on, "(?:keep|leave) \(mac) (?:awake|on|from sleeping|from locking)|keep it awake|stay awake|(?:turn|switch) on stay awake|(?:turn|switch) stay awake on|(?:don't|do not|never) let \(mac) (?:sleep|go to sleep|fall asleep|lock)|(?:stop|prevent) \(mac) (?:from )?(?:sleeping|locking|going to sleep)|caffeinate(?: \(mac))?"
                + "|(?:请)?(?:让|把)?(?:我的)?(?:电脑|mac|屏幕|它)?(?:保持)(?:唤醒|常亮|清醒|开着|亮着)|(?:请)?(?:别|不要)让(?:我的)?(?:电脑|mac|屏幕|它)(?:睡眠|休眠|睡着|锁屏|锁定|熄灭|黑屏)|(?:打开|开启)(?:保持唤醒|防休眠)(?:模式)?"),
        ]
        guard let kind = kinds.first(where: { says($0.1) })?.0 else { return nil }
        found.kind = kind
        if kind == .more, found.minutes == nil { found.minutes = 30 }
        return found
    }

    // MARK: Times

    private static let number = #"(?:\d+(?:\.\d+)?|an?|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|fifteen|twenty|thirty|forty|forty-five|forty five|fifty|sixty|ninety|half an|half a|a couple of|a few)"#
    private static let hanzi = #"(?:\d+(?:\.\d+)?|半|[一二两三四五六七八九十]+)"#
    private static let length = #"(?:\s*\b(?:for|by)(?: the next| another)?)?\s*(?:\b(?:another )?\#(number)(?: and a half)? ?(?:more )?(?:hours?|hrs?|h|minutes?|mins?|days?)\b(?: and a half)?(?: (?:and )?\#(number) (?:minutes?|mins?))?)|(?:\#(hanzi)个?半?(?:小时|钟头|分钟|天)(?:半|\#(hanzi)分钟?)?)"#

    static func minutes(_ text: String) -> Int? {
        var total = 0.0, isFound = false
        guard let re = try? NSRegularExpression(pattern: #"(\#(number))( and a half)? ?(?:more )?(hours?|hrs?|h|minutes?|mins?|days?)\b( and a half)?|(\#(hanzi))(个?半)?个?(小时|钟头|分钟?|天)(半)?"#) else { return nil }
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            func part(_ n: Int) -> String? { Range(m.range(at: n), in: text).map { String(text[$0]) } }
            guard let count = part(1).flatMap(value) ?? part(5).flatMap(chineseValue), let unit = part(3) ?? part(7) else { return nil }
            let half = part(2) != nil || part(4) != nil || part(6)?.contains("半") == true || part(8) != nil ? 0.5 : 0
            total += (count + half) * (unit.hasPrefix("h") || ["小时", "钟头"].contains(unit) ? 60 : unit.hasPrefix("d") || unit == "天" ? 1440 : 1)
            isFound = true
        }
        return isFound ? Int(total.rounded()) : nil
    }

    private static func value(_ word: String) -> Double? {
        let words: [String: Double] = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20,
                                       "thirty": 30, "forty": 40, "forty-five": 45, "forty five": 45, "fifty": 50, "sixty": 60, "ninety": 90, "half an": 0.5, "half a": 0.5, "a couple of": 2, "a few": 3]
        return Double(word) ?? words[word]
    }

    private static func chineseValue(_ word: String) -> Double? {
        if let number = Double(word) { return number }
        if word == "半" { return 0.5 }
        let digits: [Character: Double] = ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        let parts = word.split(separator: "十", omittingEmptySubsequences: false)
        guard parts.count <= 2, parts.allSatisfy({ $0.count <= 1 }) else { return nil }
        if parts.count == 1 { return word.first.flatMap { digits[$0] } }
        return (parts[0].first.flatMap { digits[$0] } ?? 1) * 10 + (parts[1].first.flatMap { digits[$0] } ?? 0)
    }

    static func spoken(_ minutes: Int, inChinese: Bool) -> String {
        let (days, hours, rest) = (minutes / 1440, minutes / 60 % 24, minutes % 60)
        if inChinese { return [days > 0 ? "\(days) 天" : nil, hours > 0 ? "\(hours) 小时" : nil, rest > 0 ? "\(rest) 分钟" : nil].compactMap { $0 }.joined(separator: " ") }
        func count(_ n: Int, _ unit: String) -> String? { n == 0 ? nil : "\(n) \(unit)\(n == 1 ? "" : "s")" }
        return [count(days, "day"), count(hours, "hour"), count(rest, "minute")].compactMap { $0 }.joined(separator: " and ")
    }

    // MARK: Doing it

    /// What was said, over what is chosen in Settings.
    @MainActor func plan(over wanted: Away.Plan? = nil) -> Away.Plan {
        let chosen = wanted ?? .chosen
        if kind == .away { return .away(minutes: hasNoLimit ? nil : minutes ?? Int(AppSettings.shared.awayHours * 60)) }
        return Away.Plan(minutes: hasNoLimit ? nil : minutes ?? chosen.minutes, withLidClosed: withLidClosed ?? chosen.withLidClosed, blackScreen: blackScreen ?? chosen.blackScreen)
    }

    @MainActor func carryOut(_ other: Away? = nil) throws -> String {
        let away = other ?? .shared
        switch kind {
        case .off:
            let wasOn = away.isOn
            away.end()
            return !wasOn ? (inChinese ? "保持唤醒没有开启。" : "Stay awake wasn't on.") : inChinese ? "好，Mac 会照常睡眠。" : "Okay, your Mac sleeps as usual again."
        case .more where away.isOn:
            guard away.timeLeft != nil else { return inChinese ? "没有时间限制，会一直保持唤醒。" : "It has no time limit, so it goes on until you turn it off." }
            away.extend(minutes: minutes ?? 30)
        default: try away.start(plan())
        }
        return Self.describe(away, inChinese: inChinese)
    }

    @MainActor static func describe(_ away: Away, inChinese: Bool) -> String {
        let plan = away.plan, minutes = away.timeLeft.map { Int(($0 / 60).rounded()) }
        if inChinese {
            let time = minutes.map { "接下来 \(spoken($0, inChinese: true))，" } ?? "在你关闭之前，"
            return time + "Mac 会保持唤醒" + (plan.withLidClosed ? "，合上盖子也一样。" : "。") + (plan.blackScreen ? "屏幕已变黑，有人碰它就会锁定。" : plan.withLidClosed ? "打开盖子时会锁定。" : "")
        }
        let time = minutes.map { "for \(spoken($0, inChinese: false))" } ?? "until you turn it off"
        return "Your Mac stays awake \(time)" + (plan.withLidClosed ? ", also with the lid closed." : ".") + (plan.blackScreen ? " The screen is black, and it locks if someone touches it." : plan.withLidClosed ? " It locks when the lid is opened." : "")
    }
}
