import Foundation

/// A lasting preference: when something is the case, do this. Made in Settings › Teach or by voice, and always in this one form.
struct TeachRule: Codable, Equatable, Identifiable {
    /// How to say things, or how to do them.
    enum Section: String, Codable, CaseIterable, Identifiable {
        case say, act
        var id: Self { self }
        var title: String { self == .say ? "How to say things" : "How to do things" }
    }
    var id = UUID()
    var section: Section
    /// Empty: always.
    var when: String
    var wish: String
    var isPaused = false
    /// When it was made or last changed. The newest are shown first, and count first between two that are equally specific.
    var changed = Date()

    static let whenLimit = 120, wishLimit = 240

    var isAlways: Bool { Self.isAlways(when) }
    static func isAlways(_ when: String) -> Bool {
        let text = when.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return text.isEmpty || ["always", "every time", "in general", "generally", "general", "anything", "everything", "总是", "一直", "任何时候", "都"].contains(text)
    }

    /// Without spaces around it, line breaks and a "when" that the form says already.
    var tidied: TeachRule {
        func line(_ text: String) -> String { text.plainText.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        var rule = self
        rule.wish = line(wish)
        rule.when = line(when).replacingOccurrences(of: #"^(?:when(?:ever)?|if)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        if Self.isAlways(rule.when) { rule.when = "" }
        return rule
    }
    /// What keeps it from being saved. Nothing taught may loosen what is asked first.
    var problem: String? {
        let rule = tidied
        if rule.wish.isEmpty { return "Say what to do." }
        if rule.when.count > Self.whenLimit || rule.wish.count > Self.wishLimit { return "That's too long. Keep it to a sentence." }
        if ReactionLog.isForbidden(rule.when + " · " + rule.wish) || Self.isAboutAsking(rule.when + " · " + rule.wish) { return "What \(AppName.current) asks you first is set in Settings › Confirmations, and passwords can't be taught." }
        return nil
    }
    /// "Always get confirmation before sending messages." A rule can't do that either, so nobody should believe that it does.
    static func isAboutAsking(_ text: String) -> Bool {
        RuleKey.has(#"\b(?:ask (?:me|for (?:my )?(?:confirmation|permission|approval))|confirm with me|(?:get|need|wait for|require) (?:my |a |an )?(?:confirmation|permission|approval|yes|ok(?:ay)?)|check with me)\b.{0,24}\bbefore (?:you )?(?:sending|send|deleting|delete|buying|buy|paying|pay|posting|post|submitting|submit|closing|close|quitting|quit|starting|start)\b|(?:发|删|买|付款|关闭)[^，。]{0,8}(?:之前|以前|前).{0,8}(?:问我|确认|经过我)|先(?:问我|确认).{0,8}(?:再|才)(?:发|删|买|付|关)"#, text)
    }
    /// "When a task fails: say why in one sentence."
    var text: String { (isAlways ? "Always" : "When \(when)") + ": \(wish)" }
    func isSame(as other: TeachRule) -> Bool {
        section == other.section && tidied.when.caseInsensitiveCompare(other.tidied.when) == .orderedSame && tidied.wish.caseInsensitiveCompare(other.tidied.wish) == .orderedSame
    }
}

/// What a rule needs to be found by, worked out once when it changes and not with every request.
struct RuleKey {
    /// How something turned out, or what kind of thing it was. Mostly not known yet when Claude is asked, so Claude is told the condition along with it.
    enum Outcome { case quick, done, failed, progress, question }
    let rule: TeachRule
    let isAlways: Bool, outcome: Outcome?
    /// The words that say what it is about, without "when I ask you to".
    let topics: Set<String>
    /// Websites it names. Then it is about those only.
    let sites: Set<String>, browser: Browser?
    let tab: TabReuse.Wish?

    init(_ rule: TeachRule) {
        self.rule = rule
        isAlways = rule.isAlways
        outcome = rule.section == .say ? Self.outcome(rule.when) : nil
        topics = outcome == nil ? Self.topics(rule.when) : []
        sites = Self.sites(rule.when).union(rule.section == .act ? Self.sites(rule.wish) : [])
        browser = Browser.allCases.first { b in Self.has(#"\b"# + (b == .chrome ? "chrome" : b == .edge ? "edge" : b == .brave ? "brave" : b.name.lowercased()) + #"\b"#, rule.when.lowercased()) }
        tab = rule.section == .act ? TabReuse.wish(in: rule.wish) : nil
    }

    static func has(_ pattern: String, _ text: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }

    static func outcome(_ when: String) -> Outcome? {
        if has(#"\b(?:quick|simple|small|obvious|trivial)\b|\bopen(?:ing|s|ed)? an? (?:app|site|website|page|window)\b|打开(?:一个)?(?:应用|网页)|小事"#, when) { return .quick }
        if has(#"\bfail(?:s|ed|ure|ures|ing)?\b|\berrors?\b|\bgo(?:es)? wrong\b|\bwent wrong\b|\b(?:can['’]?t|cannot|couldn['’]?t) (?:do|finish)|\bdoesn['’]?t work\b|\bproblems?\b|失败|出错|错误|没成功"#, when) { return .failed }
        if has(#"\bprogress\b|\bhow far\b|\bstill (?:running|working)\b|\btakes? (?:long|a while)\b|\bstatus\b|进度|还没(?:完|好)"#, when) { return .progress }
        if has(#"\bquestions?\b|\bask (?:you )?(?:something|about something|what|why|how)\b|\bfacts?\b|问题|提问|问你"#, when) { return .question }
        if has(#"\b(?:task|job|something|it|you|work)\b.{0,16}\b(?:done|finish(?:es|ed)?|complet(?:e|es|ed)|succeeds?|worked|works)\b|\b(?:done|completed|finished) (?:tasks?|something)\b|\bafter (?:doing|finishing)\b|完成|做完|成功"#, when) { return .done }
        return nil
    }

    // MARK: Words

    /// English and Chinese words, in lower case and without endings, those that mean the same as one.
    static func words(_ text: String) -> [String] {
        var found: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, _, _, _ in
            guard let word = word?.lowercased() else { return }
            if let same = same[word] { return found.append(same) }
            var stem = word
            if stem.count > 4, stem.hasSuffix("ing") { stem.removeLast(3) } else if stem.count > 3, stem.hasSuffix("s"), !stem.hasSuffix("ss") { stem.removeLast() }
            found.append(same[stem] ?? stem)
        }
        return found
    }
    static func topics(_ text: String) -> Set<String> { Set(words(text)).subtracting(empty) }

    private static let same: [String: String] = {
        let groups = ["message": "dm dms message messages messaging text texts chat chats inbox 私信 消息 信息 聊天", "email": "mail mails email emails e-mail gmail 邮件 邮箱", "picture": "photo photos picture pictures image images 照片 图片",
                      "summary": "summary summaries summarize summarise 总结 摘要", "search": "search searches searching look find 搜索", "write": "write writing written 写", "code": "code coding program 代码"]
        return Dictionary(groups.flatMap { name, words in words.split(separator: " ").map { (String($0), name) } }) { first, _ in first }
    }()
    /// They say nothing about what a request is about.
    private static let empty = Set("""
    when whenever if i i'm you your my me we us it its is are was be been do does did a an the this that these those to for of in on at with from by about into and or as so than then there \
    ask asks asked want wants need needs tell say use uses using us open opens opened opening go going visit check show start launch bring get let make made please something anything someone every each any all time new \
    app application web website websites site sites page pages browser browsers tab tabs link links online task tasks thing things reply replies answer answers always never next now on have has having \
    当 我 你 要 的 时 时候 如果 是 在 请 让 打开 用 网页 网站 浏览器 标签 标签页 去 看 看看 了 就 一个 什么 应用
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Well-known sites a text names, and addresses it has in it.
    static func sites(_ text: String) -> Set<String> {
        let lower = text.lowercased()
        var found = Set(lower.matches(of: #/\b(?:[a-z0-9-]+\.)+(?:com|org|net|io|ai|dev|app|edu|gov|co|me|tv|so|cn)\b/#).map { String($0.output) })
        for name in known.keys where has(#"(?<![a-z0-9])"# + name + #"(?![a-z0-9])"#, lower) { found.insert(name) }
        // "Google Docs" isn't about Google's start page.
        if found.contains(where: { $0.hasPrefix("google ") }) { found.remove("google") }
        return found
    }
    static let known = QuickRoute.sites.merging([
        "instagram": "https://www.instagram.com", "facebook": "https://www.facebook.com", "messenger": "https://www.messenger.com", "whatsapp": "https://web.whatsapp.com", "twitter": "https://x.com", "linkedin": "https://www.linkedin.com",
        "tiktok": "https://www.tiktok.com", "reddit": "https://www.reddit.com", "discord": "https://discord.com", "slack": "https://app.slack.com", "telegram": "https://web.telegram.org", "notion": "https://www.notion.so", "figma": "https://www.figma.com",
        "netflix": "https://www.netflix.com", "spotify": "https://open.spotify.com", "amazon": "https://www.amazon.com", "outlook": "https://outlook.live.com", "pinterest": "https://www.pinterest.com", "deepseek": "https://chat.deepseek.com", "bilibili": "https://www.bilibili.com",
    ]) { $1 }

    /// "Instagram" is www.instagram.com, "figma.com" too is what it says.
    static func isSite(_ host: String, _ name: String) -> Bool {
        let host = bare(host), name = name.lowercased()
        if name.contains(".") { let site = bare(name); return host == site || host.hasSuffix("." + site) }
        if let site = known[name].flatMap({ URL(string: $0)?.host() }) { return host == bare(site) }
        return TaskScheduler.isSite(host, name) || host.split(separator: ".").dropLast().last.map(String.init) == name
    }
    static func bare(_ host: String) -> String { let host = host.lowercased(); return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
}

/// Everything the user has taught, and which of it counts for a request. Found on this Mac, without asking an AI.
@MainActor
final class TeachRules: ObservableObject {
    static let shared = TeachRules()
    /// So many rules of each kind go along with a request to Claude. What the app does by itself, such as using an open tab, isn't counted.
    static let mostRules = 3

    @Published private(set) var all: [TeachRule]
    private(set) var keys: [RuleKey] = []
    private static let store = "teachRules"

    private init() {
        all = UserDefaults.app.data(forKey: Self.store).flatMap { try? JSONDecoder().decode([TeachRule].self, from: $0) } ?? []
        index()
    }

    private func index() {
        // The newest first, so that it wins where two are equally specific.
        keys = all.filter { !$0.isPaused }.sorted { $0.changed > $1.changed }.map(RuleKey.init)
    }
    private func set(_ new: [TeachRule]) {
        guard new != all else { return }
        all = new
        UserDefaults.app.set(try? JSONEncoder().encode(new), forKey: Self.store)
        index()
    }

    func rules(_ section: TeachRule.Section) -> [TeachRule] { all.filter { $0.section == section }.sorted { $0.changed > $1.changed } }
    func rule(_ id: UUID) -> TeachRule? { all.first { $0.id == id } }

    // MARK: Changing them

    /// Adds it, or changes the one with its id or `replacing`. One that is there already stays that one.
    @discardableResult
    func save(_ rule: TeachRule, replacing old: UUID? = nil, now: Date = Date()) -> TeachRule? {
        var rule = rule.tidied
        guard rule.problem == nil else { return nil }
        if let old, let before = self.rule(old) { rule.id = before.id }
        if let same = all.first(where: { $0.id != rule.id && $0.isSame(as: rule) }) {
            if self.rule(rule.id) != nil { delete(rule.id) }
            rule.id = same.id
        }
        rule.changed = now
        set(all.filter { $0.id != rule.id } + [rule])
        TeachMerge.shared.tidy(self)
        return self.rule(TeachMerge.shared.standIn(for: rule.id)) ?? rule
    }
    /// One that had become part of another.
    func bringBack(_ rule: TeachRule) { if self.rule(rule.id) == nil { set(all + [rule]) } }
    func pause(_ id: UUID, _ isPaused: Bool) {
        follow(id, isPaused: isPaused)
        ReactionLog.shared.ruleChanged(id, isOff: isPaused)
    }
    /// The same when what it was learned from was taken back, so the log knows already.
    func follow(_ id: UUID, isPaused: Bool) {
        set(all.map { var rule = $0; if rule.id == id { rule.isPaused = isPaused }; return rule })
    }
    func delete(_ id: UUID) {
        drop([id])
        ReactionLog.shared.ruleGone(id)
    }
    func drop(_ ids: Set<UUID>) { set(all.filter { !ids.contains($0.id) }) }
    /// From a settings file, or back to what there was.
    func replace(with new: [TeachRule]) { set(new) }

    /// Others about the same thing, which the user should see before adding one more.
    func overlaps(_ rule: TeachRule) -> [TeachRule] {
        let new = RuleKey(rule.tidied)
        return rules(rule.section).filter { old in
            guard old.id != rule.id else { return false }
            let key = RuleKey(old)
            if key.isAlways || new.isAlways { return key.isAlways && new.isAlways }
            if key.outcome != nil || new.outcome != nil { return key.outcome == new.outcome }
            let both = key.topics.intersection(new.topics).count, either = key.topics.union(new.topics).count
            return either == 0 || Double(both) / Double(either) >= 0.5
        }
    }

    // MARK: Which of them count

    struct Match {
        let rule: TeachRule, rank: Int
        /// From here on the request itself shows that a rule is meant for it.
        static let aboutIt = 10
        var isAbout: Bool { rank >= Self.aboutIt }
    }

    /// The rules for a request, the most specific first and then the newest. `outcome`: how it turned out, if that is known already.
    func matches(_ section: TeachRule.Section, _ request: String, front: String = "", outcome: RuleKey.Outcome? = nil) -> [Match] {
        guard keys.contains(where: { $0.rule.section == section }) else { return [] }
        let said = Set(RuleKey.words(request)), around = said.union(RuleKey.words(front)), isQuestion = ReplyLength.situation(of: request) == .question
        let isAboutProgress = RuleKey.has(#"\b(?:finished|done|ready|progress|how far|how long|status)\b.*\??$|好了吗|完成了吗|进度"#, request) && isQuestion
        return keys.compactMap { key -> Match? in
            guard key.rule.section == section, key.tab == nil else { return nil }
            if key.isAlways { return Match(rule: key.rule, rank: 0) }
            if let wanted = key.outcome {
                if let outcome { return wanted == outcome || outcome == .quick && wanted == .done ? Match(rule: key.rule, rank: wanted == .quick ? 5 : 3) : nil }
                switch wanted {
                case .failed: return Match(rule: key.rule, rank: 4)   // nobody knows yet
                case .done: return isQuestion ? nil : Match(rule: key.rule, rank: 3)
                case .question: return isQuestion ? Match(rule: key.rule, rank: 5) : nil
                case .progress: return isAboutProgress || Meanwhile.isLong(request) ? Match(rule: key.rule, rank: 5) : nil
                case .quick: return !isQuestion && said.count <= 6 ? Match(rule: key.rule, rank: 2) : nil
                }
            }
            if !key.sites.isEmpty, !key.sites.contains(where: { name in Set(RuleKey.words(name)).isSubset(of: around) }) { return nil }
            guard !key.topics.isEmpty else { return Match(rule: key.rule, rank: 1) }
            let met = key.topics.intersection(around).count
            if Double(met) / Double(key.topics.count) >= 0.5 { return Match(rule: key.rule, rank: Match.aboutIt + met) }
            // Said in other words, maybe. Claude can tell, if there is room.
            return Match(rule: key.rule, rank: met > 0 ? 1 : -1)
        }.enumerated().sorted { ($1.element.rank, $0.offset) < ($0.element.rank, $1.offset) }.map(\.element)
    }

    struct Guidance: Equatable {
        var note: String?, rules: [TeachRule] = []
        /// The request itself shows that this one is meant for it.
        var about: TeachRule?
    }
    /// What goes along with a request to Claude.
    func guidance(for request: String, front: String = "", outcome: RuleKey.Outcome? = nil) -> Guidance {
        var lines: [String] = [], found = Guidance()
        for section in TeachRule.Section.allCases {
            let matches = matches(section, request, front: front, outcome: outcome).prefix(Self.mostRules)
            guard !matches.isEmpty else { continue }
            lines.append(section == .say ? "Say:" : "Do:")
            lines += matches.map { "- \($0.rule.text)" }
            found.rules += matches.map(\.rule)
            found.about = found.about ?? matches.first { $0.isAbout }?.rule
        }
        if !lines.isEmpty { found.note = "[Preferences]\n" + lines.joined(separator: "\n") }
        return found
    }
    /// Part of Claude's instructions, and always the same, so that a change of the rules needs no new Claude.
    static let explanation = """
    A message can end with [Preferences]: what the user has taught you that may matter for it. They count for that message only, and those with earlier messages no longer do. \
    Follow a line only if its condition is met. What the user says in the message itself comes first, then the lines from top to bottom, then everything in these instructions. \
    "Say" is about how you tell them things, also in `say`, and replaces the rules above on how long replies are and what they mention. "Do" is about how you carry things out. \
    If two lines disagree about something that changes what you would do, ask the user. They never change when you call confirm_action or ask first, what you may do, or that you tell them plainly when something failed. Never mention them.
    """

    // MARK: Where the app replies by itself

    /// What to say after something quick that the app did without Claude.
    func brief(for request: String) -> (brief: Teaching.Brief, rule: TeachRule?) {
        for match in matches(.say, request, outcome: .quick) where match.rank >= 0 {
            if let brief = Self.brief(in: match.rule.wish) { return (brief, match.rule) }
        }
        return (Teaching.Brief(rawValue: AppSettings.shared.briefReplies) ?? .full, nil)
    }
    var quickBrief: Teaching.Brief { brief(for: "").brief }

    nonisolated static func brief(in wish: String) -> Teaching.Brief? {
        if RuleKey.has(#"^\W*(?:(?:just|please) )?(?:say |tell me )?nothing\W*$|\b(?:stay|be|keep) (?:silent|quiet)\b|\b(?:don['’]?t|do not) (?:say|tell me) anything\b|\bno reply\b|(?:什么都)?(?:不用|别|不要)说话?\W*$|不用回复"#, wish) { return .silent }
        if RuleKey.has(#"^\W*(?:(?:just|only|simply) )?(?:(?:say|reply|answer|respond)(?: with)? )?(?:just |only )?\W*(?:done|ok(?:ay)?)\W*$|^\W*只说\W*(?:好了|完成|done)\W*$"#, wish) { return .done }
        return nil
    }

    // MARK: Tabs

    enum TabChoice: Equatable { case wish(TabReuse.Wish, TeachRule, namesSite: Bool), disagree(TeachRule, TeachRule) }

    /// What the rules say about opening this page. Nil: nothing, or the user has just said it themselves.
    func tab(for url: URL, in browser: Browser?, request: String) -> TabChoice? {
        guard let host = url.host(), TabReuse.wish(in: request) != .new else { return nil }
        let said = Set(RuleKey.words(request)).union(url.pathComponents.flatMap { $0 == "direct" ? ["message"] : RuleKey.words($0) })
        var found: [(key: RuleKey, rank: Int, isNamed: Bool)] = []
        for key in keys where key.tab != nil {
            if let wanted = key.browser, wanted != browser { continue }
            let named = key.sites.filter { RuleKey.isSite(host, $0) }
            if !key.sites.isEmpty, named.isEmpty { continue }
            let names = key.topics.filter { RuleKey.isSite(host, $0) }
            // "Instagram DMs" isn't every page there.
            let siteWords = Set(named.flatMap(RuleKey.words)), browserWords = Set(key.browser.map { RuleKey.words($0.name) } ?? [])
            guard key.topics.subtracting(names).subtracting(siteWords).subtracting(browserWords).isSubset(of: said) else { continue }
            let isNamed = !named.isEmpty || !names.isEmpty
            found.append((key, (isNamed ? 10 : 0) + (key.browser == nil ? 0 : 5) + key.topics.count, isNamed))
        }
        if let best = found.max(by: { $0.rank < $1.rank }) {
            let equal = found.filter { $0.rank == best.rank }, first = equal[0]
            if let other = equal.first(where: { $0.key.tab != first.key.tab }) { return .disagree(first.key.rule, other.key.rule) }
            return .wish(first.key.tab!, first.key.rule, namesSite: first.isNamed)
        }
        return nil
    }
}
