import Foundation

/// What the user's words say about something that was just done: praise, "no", a correction. Rules only, for clear phrases in English and Chinese.
/// Missing one is better than seeing one that isn't there, so anything doubtful is nil or `unclear`.
struct Reaction: Codable, Equatable {
    enum Kind: String, Codable { case praise, wrong, correction, undone, again, stopped, manner, unclear }
    /// What it is about, so that "too long" never counts against a task that went well.
    enum Target: String, Codable { case heard, action, reply }

    let kind: Kind
    var target = Target.action
    /// What they wanted instead, if they said it.
    var meant: String?
    var sure: Double
    /// Nothing else was asked for in the same breath.
    var isWhole = true

    var value: Double {
        switch kind { case .praise: 1; case .wrong: -1; case .undone: -0.8; case .correction: -0.7; case .again, .manner: -0.5; case .stopped: -0.3; case .unclear: 0 }
    }
    var reward: Double { (value * sure * 100).rounded() / 100 }

    // MARK: Reading

    /// `answering`: the last reply ended with a question, so a plain "no" or "that works" is an answer to it.
    static func read(_ text: String, answering: Bool = false) -> Reaction? {
        guard text.count <= 160 else { return nil }
        if Teaching.isCorrection(text) { return Reaction(kind: .manner, target: .reply, sure: 0.95) }
        let said = text.replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !said.isEmpty else { return nil }
        if answering, has(#"^(?:no|nope|nah|yes|yeah|yep|not)\b|^(?:不|是|对|好)"#, said) { return nil }
        let reaction = said.unicodeScalars.contains(where: { $0.properties.isIdeographic }) ? chinese(said) : english(said)
        return answering && reaction?.kind == .praise ? nil : reaction   // Claude is waiting for it
    }

    /// "Don't learn from that": the last entry goes.
    static func asksToForget(_ text: String) -> Bool {
        has(#"^\W*(?:please\s+)?(?:forget\s+(?:that|this)|don['’]?t\s+(?:learn\s+from|remember|log|save)\s+(?:that|this|it))\W*$|^\W*(?:请)?(?:(?:别|不要)(?:记住?|学)(?:这个|这次|刚才的)?|忘掉(?:这个|这次|刚才的))\W*$"#, text)
    }

    private static let opener = #"(?:(?:yes|yeah|yep|ok|okay|oh|wow|ah|hey|ha|haha|well|jarvis|aurafall)[\s,.!]+)*"#
    private static let praise = #"(?:perfect(?:ly done)?|(?:(?:very|really|so|pretty|super) )?(?:great|good|nice|excellent|amazing|awesome|fantastic)(?: (?:job|work|one|stuff))?|spot on|(?:that |this |it )?looks (?:good|great|right|perfect|nice)|great|excellent|awesome|amazing|fantastic|wonderful|brilliant|superb|lovely|nicely done|nice|good|well done|(?:i )?love (?:it|that|this)|exactly(?: right)?|(?:that|this|it)(?:'s| is| was) (?:so |really |very |just |absolutely |exactly )*(?:it|the one|right|correct|perfect|great|good|nice|amazing|awesome|excellent|brilliant|what i (?:wanted|meant|asked for))|(?:that|it|this) work(?:s|ed)(?: (?:now|great|well|perfectly))?|not bad|you(?:'re| are) (?:the best|amazing|great|awesome))"#
    private static let thanks = #"(?:thank(?:s| you)(?: so much| very much| a lot)?|cheers)"#
    private static let broken = #"\b(?:broken?|wrong|worse|gone|lost|crash\w*|frozen|stuck|error|fail\w*|not|isn't|doesn't|didn't|won't|can't)\b|坏|不对|错|没了|不见|不行|没用|崩|卡|报错|更差"#

    private static func english(_ said: String) -> Reaction? {
        if has(#"^(?:no (?:problem|worries|need|thanks|thank you|idea|rush|more|hurry|way)|not (?:now|yet|today|sure|really|necessarily)|nothing|never mind)\b"#, said) { return nil }
        if has(#"^(?:oh|just) (?:great|perfect|wonderful|brilliant|lovely|nice)$|\bthanks for nothing$|^(?:nice|good) try$|^(?:hm+|huh|what|really|seriously|are you (?:sure|serious))$"#, said) { return Reaction(kind: .unclear, sure: 0) }
        if has(#"^(?:(?:please|no|jarvis|can you|could you)[\s,.!]+)*(?:undo(?: (?:that|it|this|what you (?:just )?did))?|revert (?:that|it|this)|(?:put|change|turn|switch|move) (?:it|that|them) back|take that back)$"#, said) { return Reaction(kind: .undone, sure: 0.9) }

        if has("^\(opener)(?:\(praise)|\(thanks))(?:[\\s,.!]+(?:\(praise)|\(thanks)|jarvis|so much|and))*$", said) {
            let isOnlyThanks = !has("\\b\(praise)\\b", said)   // often just politeness
            return Reaction(kind: .praise, sure: isOnlyThanks ? 0.5 : has("^\(opener)(?:good|nice|not bad)$", said) ? 0.8 : 0.95)
        }
        if let rest = part(1, "^\(opener)(?:\(praise)|\(thanks))\\s*(?:[,.!;:]+\\s*|\\s+(?=(?:now|but|and)\\b))(.+)$", said) { return praised(rest) }

        if has(#"^(?:(?:no|nope|jarvis)[\s,.!]+)*(?:(?:that|this|it)(?: is|'s|) (?:not|isn't|wasn't) (?:right|correct|it|working|the (?:one|right (?:one|\w+))|what i (?:wanted|meant|asked(?: for)?))|(?:that|this|it) (?:isn't|wasn't) (?:right|correct|it|working|the (?:one|right (?:one|\w+))|what i (?:wanted|meant|asked(?: for)?))|not like (?:that|this)|you (?:just )?(?:\w+) (?:it |the )?wrong(?: \w+)?)$"#, said), !has("heard", said) { return Reaction(kind: .wrong, sure: 0.95) }
        if has(#"\b(?:you (?:misheard(?: me| it| that)?|heard (?:me |it |that )?wrong)|not what i said)$"#, said) { return Reaction(kind: .wrong, target: .heard, sure: 0.95) }
        if has(#"^(?:no|nope|nah)(?:[\s,.!]+(?:no|nope|nah))*$"#, said) { return Reaction(kind: .wrong, sure: 0.8) }
        if has(#"^(?:(?:no|nope|oh|sorry|jarvis)[\s,.!]+)*(?:(?:(?:that|this|it)(?:'s| is| was) |you(?:'re| are| got (?:it|that)) )?(?:all |totally |completely |just |still )?(?:wrong|incorrect|not (?:right|correct|it|that|this|what i (?:wanted|meant|asked(?: for)?)))|(?:that|it|this) (?:didn't|did not|doesn't|does not) work|(?:that's )?(?:the )?wrong (?:one|app|window|tab|file|page|thing|place|button|folder|site)|(?:that|this|it)(?:'s| is| was) (?:bad|terrible|awful))$"#, said) {
            return Reaction(kind: .wrong, sure: 0.95)
        }
        if let rest = part(1, #"^(?:(?:no|nope|nah|wrong|that's wrong)[\s]*[,.!;:]+\s*|(?:no|nope|nah)\s+(?=(?:i (?:meant|said|wanted|asked)|the other|not|use|open|go)\b))(.+)$"#, said) {
            // "No, that's fine" and "no, thanks" turn something down.
            if has("^(?:\(thanks)|(?:that|it)(?:'s| is) (?:all|fine|ok|okay|good|it|great)|i'm (?:good|fine|ok)|need|problem|worries|leave it|don't (?:bother|worry))", rest) { return nil }
            if let again = english(rest), again.kind == .wrong || again.kind == .correction || again.kind == .undone { return again }
            return correction(rest, sure: 0.9)
        }
        if let verb = part(1, #"^(?:(?:sorry|actually|jarvis)[\s,]+)*i (meant|said|asked for|wanted) (?!to\b)(.+)$"#, said), let what = part(2, #"^(?:(?:sorry|actually|jarvis)[\s,]+)*i (meant|said|asked for|wanted) (?!to\b)(.+)$"#, said) {
            return correction(what, target: verb.lowercased() == "said" ? .heard : .action, sure: 0.9)
        }
        if let what = part(1, #"^not (?!only\b|bad\b|too\b).{1,40}?,\s*(?:but )?(.{1,60})$"#, said) { return correction(what, sure: 0.7) }
        if has(#"^(?:the )?other (?:one|window|tab|app|file)$"#, said) { return correction(said, sure: 0.7) }
        return nil
    }

    private static let chinesePraise = #"(?:做得(?:很|真|太|非常)?(?:好|棒|不错)|干得(?:好|漂亮|不错)|就是(?:这样|这个)|正是(?:这个|这样)?|没错|(?:非常|真的?|太|很|挺|好)?(?:不错|完美|厉害|棒|赞|牛|漂亮|好用)(?:极)?|(?:非常|真|太|很|挺)(?:好|对|准)|好极|对(?=[了的，。！\s]|$)|可以了)(?:了|啊|呀|哦|的)?"#
    private static let chineseThanks = #"(?:(?:太|非常|真是?)?感谢(?:你|您)?了?|谢谢(?:你|您|啦|了)?|多谢(?:了)?|辛苦了)"#
    private static let pause = #"[\s，,。.！!；;、]"#

    private static func chinese(_ said: String) -> Reaction? {
        if has(#"^对了[\s，,。]+."#, said) { return nil }   // "by the way"
        if has(#"^(?:真的吗|你确定吗?|确定吗|是吗|什么|啊)$"#, said) { return Reaction(kind: .unclear, sure: 0) }
        if has(#"^(?:请|帮我)?(?:撤销|撤回|还原|恢复原样|改回[来去]|换回[来去])(?:一下|刚才的?|它)?吧?$"#, said) { return Reaction(kind: .undone, sure: 0.9) }
        if has("\(chinesePraise)|\(chineseThanks)", said), has("^(?:\(chinesePraise)|\(chineseThanks)|\(pause)|哇|哦|嗯|好的|可以的)+$", said) {
            return Reaction(kind: .praise, sure: !has(chinesePraise, said) ? 0.5 : has("^对[了的]?$", said) ? 0.6 : 0.95)
        }
        if let rest = part(1, "^(?:\(chinesePraise)|\(chineseThanks))\(pause)+(.+)$", said) { return praised(rest) }

        if has(#"^(?:你|是不是)?听错了?$|^我(?:没|没有)(?:这么|那么|这样|那样)说$|^我说的不是(?:这个|这样|那个)$"#, said) { return Reaction(kind: .wrong, target: .heard, sure: 0.95) }
        if has("^(?:不|不是|不对|不好)$", said) { return Reaction(kind: .wrong, sure: has("^不对$", said) ? 0.95 : 0.8) }
        if has("^(?:(?:不|不对|不是|错了)\(pause)*)*(?:你|这个?|那个|还是|完全|都|又|好像|全)*(?:不对|错|搞错|弄错|做错|打错|打开错|开错|点错|选错|不行|没用|不是(?:这个|那个|这样|那样)(?:窗口|标签页?|文件|页面|软件|应用|按钮)?|不是我(?:想要|要|说|想)的(?:那个)?)(?:了|啊|呀|啦)?$", said) { return Reaction(kind: .wrong, sure: 0.95) }
        let own = #"^(?:(?:不|不对|不是|错了)[\s，,。.！!]*)?我(说的是|是说|指的是|是指|要的是|想要的是)(.+)$"#
        if let how = part(1, own, said), let what = part(2, own, said), !isQuestion(what) { return correction(what, target: how.contains("说") ? .heard : .action, sure: 0.9) }
        if let what = part(1, #"^不是.{1,15}?[\s，,]*(?:而)?是(.{1,30})$"#, said), !isQuestion(what) { return correction(what, sure: 0.8) }
        if let rest = part(1, "^(?:不对|不是|错了|不)\(pause)+(.+)$", said) {
            if has("^(?:\(chineseThanks)|用了?|需要|没事|没关系|算了)", rest) { return nil }
            if let again = chinese(rest), again.kind == .wrong || again.kind == .correction || again.kind == .undone { return again }
            return correction(rest, sure: 0.9)
        }
        return has("^(?:另外?一个|另外那个)(?:窗口|标签页?|文件)?$", said) ? correction(said, sure: 0.7) : nil
    }

    /// "Great, now open Safari" is praise and a request, "great, now it's broken" isn't praise, and in "great. No, wait" the end counts.
    private static func praised(_ rest: String) -> Reaction? {
        if var later = read(rest), later.kind != .unclear { later.sure = min(later.sure, 0.9); return later }
        return has(broken, rest) ? Reaction(kind: .wrong, sure: 0.6, isWhole: false) : Reaction(kind: .praise, sure: 0.7, isWhole: false)
    }

    private static func correction(_ rest: String, target: Target = .action, sure: Double) -> Reaction {
        var what = rest.replacingOccurrences(of: #"^(?:i (?:meant|said|wanted|asked for)|it's|use|but|而是|是|用)\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
        what = what.replacingOccurrences(of: #"[\s,，]*(?:\b(?:not|instead of)\b.*|，?不是.*|\b(?:instead|please)\b)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        what = what.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let isHeard = has(#"^i said\b"#, rest)
        return Reaction(kind: .correction, target: isHeard ? .heard : target, meant: what.isEmpty ? nil : String(what.prefix(80)), sure: sure, isWhole: false)
    }

    private static func isQuestion(_ text: String) -> Bool { has("[吗呢？?]$", text) }
    private static func has(_ pattern: String, _ text: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    private static func part(_ n: Int, _ pattern: String, _ text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive), let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: n), in: text) else { return nil }
        return String(text[range])
    }

    // MARK: Asking for the same thing again

    /// The same request in the same words, give or take "please" and "the". Close isn't enough: "open tab 2" isn't "open tab 1" again.
    static func isSameRequest(_ a: String, _ b: String) -> Bool {
        let words = plain(a)
        return !words.isEmpty && words == plain(b) && !has(#"\b(?:next|previous|again|more|another|new|back|forward|scroll|down|left|right|louder|quieter|volume|undo|redo|press|click|close|skip|play|pause|refresh|reload|zoom|add|time|weather)\b|下一|上一|再|新|滚|往|翻|大声|小声|音量|按|点|关闭|播放|暂停|刷新|放大|缩小|天气"#, a)
    }
    static func sameWords(_ a: String, _ b: String) -> Bool { !plain(a).isEmpty && plain(a) == plain(b) }
    private static let fillers: Set<String> = ["the", "a", "an", "my", "please", "just", "jarvis", "aurafall", "up", "can", "could", "would", "you", "me", "for", "i", "want", "need", "to"]
    private static func plain(_ request: String) -> [String] {
        let bare = QuickRoute.core(request).lowercased().replacingOccurrences(of: "请|帮我|给我|麻烦你?|能不能|可以|一下|吧|把|你|我想|我要|了", with: "", options: .regularExpression)
        return bare.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !fillers.contains($0) }.map { ["launch", "start", "show"].contains($0) ? "open" : $0.replacingOccurrences(of: "启动", with: "打开") }
    }

    // MARK: What is kept

    /// Requests are kept to learn from, but not what is dictated or sent, nor passwords, addresses and long numbers. Rules can miss something, which is why the log is encrypted too.
    static func redacted(_ text: String) -> String {
        var s = text
        for (pattern, template) in [
            (#"[“"「『][^”"」』]*[”"」』]"#, "[text]"),
            (#"(?:https?://)?(?:[^\s/@]+@)?((?:[\w-]+\.)+[a-z]{2,})(?::\d+)?[/?#][^\s，。]*"#, "$1"),
            (#"\b(pass(?:word|code|phrase)|pin|secret (?:key|code|word)|api key|token|cvv|security code)\b.*"#, "$1 [hidden]"), ("(密码|口令|验证码|密钥).*", "$1[hidden]"),
            (#"[\w.+-]+@[\w-]+(?:\.[\w-]+)+"#, "[email]"),
            (#"\b(type|dictate|write|enter|paste|jot|note)\b[:\s]+(?!\[).+"#, "$1 [text]"),
            (#"\b(send|post|tweet|comment|remind)\b(.*?)\b(that|saying|says|to say)\b.+"#, "$1$2$3 [text]"),
            (#"\b(text|tell|message|email|reply|respond|answer)\s+((?:to\s+|with\s+)?(?!me\b)[^\s\[]+)\s+.+"#, "$1 $2 [text]"),
            ("(输入|打字|写下|写上|写|记下|记录|粘贴|备注)(?!\\[).+", "$1[text]"),
            ("(给.{1,10}?(?:发|留|写).{0,6}?(?:说|：|:|，|,)).+", "$1[text]"),
            ("(发(?:消息|信息|短信|微信|邮件)?给|告诉|回复|通知)(?!我)(.{1,8}?)(说|：|:|，|,).+", "$1$2$3[text]"),
            ("(告诉|回复|通知)(?!我)([^\\[\\s]{2})[^\\[].*", "$1$2[text]"),
            (#"\d(?:[ -]?\d){5,}"#, "[number]"),
        ] { s = s.replacingOccurrences(of: pattern, with: template, options: [.regularExpression, .caseInsensitive]) }
        return String(s.prefix(300))
    }
}
