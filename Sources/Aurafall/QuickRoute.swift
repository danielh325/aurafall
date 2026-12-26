import AppKit

/// Requests simple enough to run at once, without a round trip to Claude.
/// Only whole-sentence matches count, so "open Notes and write a list" still goes to Claude.
enum QuickRoute: Equatable {
    case openApp(String), openURL(URL), askSentient(String)
    case scroll(Int)                          // pixels, positive is down
    case press(String, done: String)
    case type(String)
    case clickHere(CGMouseButton, count: Int) // wherever the pointer is
    case otherWindow(app: String?)            // nil = the front app
    case away(Bool)

    private static let sentientName = #"(?:os\s+)?senti(?:ent|ant|nel|nal)(?:\s+os)?"#
    private static let webEndings = "com|org|net|io|ai|dev|app|edu|gov|co|me|tv"
    private static let lead = #"^(?:(?:um+|uh+|ok(?:ay)?|hey|aura\s?fall|now|so|please|just|(?:can|could|would|will)\s+you|i\s+want(?:\s+you)?\s+to|i\s+need\s+you\s+to|let'?s)[\s,]+)+"#
    private static let trail = #"(?:[\s,]+(?:please|for\s+me|now|thanks|thank\s+you))*[\s.!?]*$"#
    private static let go = #"(?:go|switch|change|move|jump)(?:\s+over)?\s+to\s+"#
    private static let sites = [
        "youtube": "https://www.youtube.com", "gmail": "https://mail.google.com", "google": "https://www.google.com",
        "github": "https://github.com", "chatgpt": "https://chatgpt.com", "claude": "https://claude.ai",
        "vercel": "https://vercel.com/dashboard", "supabase": "https://supabase.com/dashboard", "stack overflow": "https://stackoverflow.com", "npm": "https://www.npmjs.com",
        "google docs": "https://docs.google.com", "google drive": "https://drive.google.com", "google calendar": "https://calendar.google.com",
    ]

    /// `appNamed` returns the installed app's name for an exact, case-insensitive match.
    static func parse(_ text: String, inBrowser: Bool = false, lastScroll: Int? = nil, appNamed: (String) -> String?) -> QuickRoute? {
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let task = capture(#"^(?:(?:please|hey|ok)\s+)?(?:ask|tell|have|get|use)\s+"# + sentientName + #"\s+(?:to\s+)?(\S.*)$"#, whole)
            ?? capture("^" + sentientName + #"\s*[,:]\s*(\S.*)$"#, whole) { return .askSentient(task) }
        let s = core(whole)
        return away(s) ?? move(s, inBrowser: inBrowser, appNamed: appNamed) ?? input(s, lastScroll: lastScroll) ?? open(s, appNamed: appNamed)
    }

    /// The request without the "hey, can you" and "please" around it.
    static func core(_ text: String) -> String {
        text.replacingOccurrences(of: lead, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: trail, with: "", options: [.regularExpression, .caseInsensitive])
    }

    private static let joints = #"\s*[,.;]?\s+(?:(?:and\s+then|and\s+after\s+that|after\s+that|then|and)[\s,]+)|\s*[,;]\s+"#
    private static func parts(_ text: String) -> [String] {
        text.replacingOccurrences(of: lead, with: "", options: [.regularExpression, .caseInsensitive]).replacingOccurrences(of: joints, with: "\u{1}", options: [.regularExpression, .caseInsensitive])
            .split(separator: "\u{1}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Everything asked for, in order, if each part is simple enough; else nil and Claude does all of it.
    static func chain(_ text: String, inBrowser: Bool = false, lastScroll: Int? = nil, appNamed: (String) -> String?) -> [QuickRoute]? {
        if let one = parse(text, inBrowser: inBrowser, lastScroll: lastScroll, appNamed: appNamed) { return [one] }
        let parts = parts(text)
        guard parts.count > 1 else { return nil }
        var routes: [QuickRoute] = [], inBrowser = inBrowser
        for part in parts {
            var route = parse(part, inBrowser: inBrowser, appNamed: appNamed)
            if route == nil, case .openApp = routes.last { route = parse("open " + part, appNamed: appNamed) }   // "open Cursor and Terminal"
            switch route {
            case nil, .askSentient: return nil
            case .openURL: inBrowser = true
            case .openApp(let name): inBrowser = Browser.allCases.contains { $0.name == name }
            default: break
            }
            routes.append(route!)
        }
        return routes
    }

    private static let doing = "run|start|stop|restart|install|commit|push|pull|type|write|make|create|add|search|find|open|ask|close|check|build"
    /// The app to open straight away in a longer request, like Cursor in "open Cursor and ask the chat to…" or "in Cursor, open…".
    /// `soFar`: the user may still say more, so just "open Cursor" or "in Cursor" counts too.
    static func firstApp(in text: String, soFar: Bool = false, appNamed: (String) -> String?) -> String? {
        let parts = parts(text)
        guard let first = parts.first else { return nil }
        if parts.count > 1 || soFar, case .openApp(let app) = parse(first, appNamed: appNamed) { return app }
        if parts.count > 1 || soFar, let app = capture(#"^in\s+(?:the\s+)?(.+)$"#, first).flatMap(appNamed) { return app }
        return (capture(#"^in\s+(?:the\s+)?(\S+(?:\s+\S+){0,2}?)\s+(?:"# + doing + #")\b"#, first)
            ?? capture("^(?:" + doing + #")\b.*\sin\s+(?:the\s+)?(.+)$"#, first)).flatMap(appNamed)
    }

    private static func away(_ s: String) -> QuickRoute? {
        let leaving = #"i(?:['’]?m|\s+am)\s+(?:leaving|heading\s+out|going\s+out|stepping\s+out)(?:\s+now)?"#, gone = #"i(?:['’]?m|\s+am)\s+(?:away|gone|out|back)"#
        if matches("^(?:" + leaving + #"[\s,.;]+(?:(?:and|but|so)\s+)?(?:please\s+)?)?keep\s+(?:working|going|running)(?:\s+(?:while|until|till)\s+"# + gone + ")?$", s),
           matches(leaving + "|" + gone, s) { return .away(true) }
        guard let state = capture(#"^(?:turn|switch)\s+(on|off)\s+away\s+mode$"#, s) ?? capture(#"^(?:turn|switch)\s+away\s+mode\s+(on|off)$"#, s) else { return nil }
        return .away(state.lowercased() == "on")
    }

    /// Keys, clicks and short typing, only when the whole request is that and nothing is left to work out.
    private static func input(_ s: String, lastScroll: Int?) -> QuickRoute? {
        if let last = lastScroll {
            if matches(#"^(?:again|more|once\s+more|keep\s+(?:going|scrolling)|scroll\s+more|another\s+page)$"#, s) { return .scroll(last) }
            if matches(#"^(?:just\s+)?(?:a\s+)?(?:little|bit|tiny)(?:\s+bit)?\s+more$"#, s) { return .scroll(last / 2) }
        }
        for (pattern, keys, done) in [
            (#"zoom\s+in"#, "cmd+=", "Zoomed in."), (#"zoom\s+out"#, "cmd+-", "Zoomed out."),
            (#"undo(?:\s+(?:that|it|this))?"#, "cmd+z", "Undid that."), (#"redo(?:\s+(?:that|it|this))?"#, "cmd+shift+z", "Redid that."),
        ] where matches("^(?:\(pattern))$", s) { return .press(keys, done: done) }
        if let said = capture(#"^(?:press|hit)\s+(?:the\s+)?(.+?)(?:\s+key)?$"#, s), let keys = keyCombo(said) { return .press(keys, done: "Pressed \(keys).") }
        if let kind = capture(#"^((?:(?:double|right|left)[\s-]+)?click)(?:\s+(?:here|there|it|that|this))?$"#, s)?.lowercased() {
            return .clickHere(kind.hasPrefix("right") ? .right : .left, count: kind.hasPrefix("double") ? 2 : 1)
        }
        if let quoted = capture(#"^type\s+["“](.+)["”]$"#, s) { return .type(quoted) }
        // "type a reply to Anna" or "type hello in the search box" need Claude to work out what or where.
        if let words = capture(#"^type\s+(.+)$"#, s), !matches(#"^(?:an?|the|my|some|this|that|out|up)\b|\b(?:and|then|in|into|on|to|with|for|from|at|about|after|before)\b|[,;:\n"“”]"#, words) {
            return .type(words)
        }
        return nil
    }

    /// "command shift T" or "cmd+t" as "cmd+shift+t"; nil unless every part is a key. A lone letter is too easily misheard.
    private static func keyCombo(_ said: String) -> String? {
        let parts = said.lowercased().components(separatedBy: CharacterSet(charactersIn: "+ -")).filter { !$0.isEmpty && $0 != "plus" }
        guard let key = parts.last, KeyCodes.code(for: key) != nil, parts.dropLast().allSatisfy({ KeyCodes.modifier($0) != nil }),
              parts.count > 1 || key.count > 1 else { return nil }
        return parts.joined(separator: "+")
    }

    /// Scrolling, tabs and windows. Tab and page shortcuts mean other things outside browsers, so there they go to Claude.
    private static func move(_ s: String, inBrowser: Bool, appNamed: (String) -> String?) -> QuickRoute? {
        if let way = capture(#"^(?:scroll\s+)?(up|down)\s+a\s+(?:little(?:\s+bit)?|bit)(?:\s+more)?$"#, s)?.lowercased() {
            return .scroll((way == "up" ? -1 : 1) * ComputerControl.pageScroll / 2)
        }
        if let way = capture(#"^(?:page\s+|scroll\s+(?:one|a)\s+page\s+)(up|down)$"#, s)?.lowercased() { return .scroll(way == "up" ? -ComputerControl.pageScroll : ComputerControl.pageScroll) }
        if let way = capture(#"^(?:keep\s+)?scroll(?:ing)?\s+(up|down)(?:\s+(?:more|again|a\s+(?:little\s+bit|bit|little)(?:\s+more)?))?$"#, s)?.lowercased() {
            return .scroll(way == "up" ? -ComputerControl.pageScroll : ComputerControl.pageScroll)
        }
        if let end = capture(#"^(?:go|scroll|jump)(?:\s+(?:all\s+the\s+way|up|down))*\s+to\s+the\s+(?:very\s+)?(top|bottom|end)(?:\s+of\s+(?:the|this)\s+page)?$"#, s)?.lowercased() {
            return .scroll(end == "top" ? -ComputerControl.edgeScroll : ComputerControl.edgeScroll)
        }
        if let app = capture("^" + go + #"(?:the\s+)?(?:other|next|another)\s+(.+?)\s+window$"#, s)
            ?? capture("^" + go + #"(?:the\s+)?(?:other|next|another)\s+window\s+(?:for|of|in|on)\s+(.+)$"#, s) {
            return appNamed(app).map { .otherWindow(app: $0) }
        }
        if matches("^(?:" + go + #"(?:the\s+)?(?:other|next|another)\s+window|(?:the\s+)?(?:other|next)\s+window|switch\s+windows?)$"#, s) { return .otherWindow(app: nil) }
        guard inBrowser else { return nil }
        for (pattern, keys, done) in [
            ("(?:" + go + #")?(?:the\s+)?(?:other|next)\s+tab|switch\s+tabs?"#, "ctrl+tab", "Next tab."),
            ("(?:" + go + #")?(?:the\s+)?(?:previous|last)\s+tab"#, "ctrl+shift+tab", "Previous tab."),
            (#"find(?:\s+(?:on|in)\s+(?:this|the)\s+page)?|(?:open|show)\s+(?:the\s+)?find(?:\s+bar)?"#, "cmd+f", "Opened find."),
            (#"(?:open\s+)?(?:an?\s+|the\s+)?new\s+ta[bg]"#, "cmd+t", "New tab."),
            (#"go\s+back(?:\s+a\s+page)?|previous\s+page"#, "cmd+[", "Went back."),
            (#"go\s+forward(?:\s+a\s+page)?"#, "cmd+]", "Went forward."),
            (#"(?:refresh|reload)(?:\s+(?:the|this))?(?:\s+(?:page|tab))?"#, "cmd+r", "Reloaded."),
        ] where matches("^(?:\(pattern))$", s) { return .press(keys, done: done) }
        return nil
    }

    private static let spelledNumbers: NumberFormatter = {
        let f = NumberFormatter()
        (f.locale, f.numberStyle) = (Locale(identifier: "en_US"), .spellOut)
        return f
    }()

    private static func open(_ s: String, appNamed: (String) -> String?) -> QuickRoute? {
        if let query = capture(#"^(?:search\s+(?:google|the\s+web|online)\s+for|google\s+search(?:\s+for)?)\s+(.+)$"#, s),
           !matches(#"\b(?:and|then)\b"#, query) {   // "… and open the first one" is more than a search
            var url = URLComponents(string: "https://www.google.com/search")!
            url.queryItems = [URLQueryItem(name: "q", value: query)]
            return url.url.map(QuickRoute.openURL)
        }
        guard let raw = capture(#"^(?:open(?:\s+up)?|launch|start|show\s+me|bring\s+up|pull\s+up|take\s+me\s+to|(?:go|switch)(?:\s+back)?(?:\s+over)?\s+to)\s+(?:the\s+)?(.+?)(?:\s+app)?$"#, s) else { return nil }
        if matches("^" + sentientName + "$", raw) { return .openApp(Sentient.appName) }
        if let app = appNamed(raw) { return .openApp(app) }
        if let port = capture(#"^local\s?host(?:\s*:\s*|\s+(?:port\s+)?)?(\d{2,5})?$"#, raw, orEmpty: true) {
            return URL(string: "http://localhost" + (port.isEmpty ? "" : ":" + port)).map(QuickRoute.openURL)
        }
        if let said = capture(#"^local\s?host\s+(?:port\s+)?(\w+\s+thousand)$"#, raw), let port = spelledNumbers.number(from: said.lowercased()) {
            return URL(string: "http://localhost:\(port)").map(QuickRoute.openURL)
        }
        if let site = sites[raw.lowercased()] { return URL(string: site).map(QuickRoute.openURL) }
        guard matches(#"^(?:https?://)?(?:[a-z0-9-]+\.)+(?:"# + webEndings + #")(?:/\S*)?$"#, raw) else { return nil }
        return URL(string: raw.contains("://") ? raw : "https://" + raw).map(QuickRoute.openURL)
    }

    private static func matches(_ pattern: String, _ s: String) -> Bool {
        s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// `orEmpty`: a match whose group is missing counts as "".
    private static func capture(_ pattern: String, _ s: String, orEmpty: Bool = false) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return Range(m.range(at: 1), in: s).map { String(s[$0]) } ?? (orEmpty ? "" : nil)
    }

    /// Does it and returns the line to show the user.
    @MainActor func run() async throws -> String {
        if let standIn = Tools.standIn { return await standIn("quick", ["route": "\(self)"]).text }
        switch self {
        case .openApp(let name):
            try await AppControl.open(name)
            return "Opened \(name)."
        case .openURL(let url):
            guard NSWorkspace.shared.open(url) else { throw ToolError.failed("Couldn't open \(url.absoluteString)") }
            return "Opened \(url.host() ?? url.absoluteString)."
        case .askSentient(let task):
            try await Sentient.ask(task)
            return "Sent to Sentient."
        case .scroll(let pixels):
            try await ComputerControl.shared.scrollHere(pixels)
            return pixels < 0 ? "Scrolled up." : "Scrolled down."
        case .press(let keys, let done):
            try AX.ensureTrusted()
            try ComputerControl.shared.press(keys)
            return done
        case .type(let text):
            try AX.ensureTrusted()
            await ComputerControl.shared.type(text)
            return "Typed it."
        case .clickHere(let button, let count):
            try await ComputerControl.shared.clickHere(button, count: count)
            return "Clicked."
        case .otherWindow(let app):
            return try await AppControl.otherWindow(of: try AppControl.find(app))
        case .away(let on):
            guard on else { Away.shared.end(); return "Away mode is off." }
            try Away.shared.start()
            return "Away mode is on. Close the lid when you go. Your Mac stays unlocked for \(AppName.current) until someone touches it."
        }
    }

    /// What to ask first when a phone wants this: it starts, sends or runs something, which whoever holds the phone may not be able to see. nil: just do it.
    func needsYes(_ language: Language) -> String? {
        let isChinese = language == .zh
        switch self {
        case .askSentient(let task): return Sentient.confirmation(task, language)
        case .press(let keys, _) where Self.isReturn(keys): return isChinese ? "在最前面的窗口里按 \(keys)" : "press \(keys) in the window in front"
        case .type(let text) where text.contains(where: \.isNewline): return (isChinese ? "输入并按回车：" : "type this and press return: ") + text.prefix(120)
        default: return nil
        }
    }
    /// With any modifiers, as ⌘⏎ sends too; to a terminal ⌃M and ⌃J are the same key.
    static func isReturn(_ keys: String) -> Bool {
        let parts = keys.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last else { return false }
        return KeyCodes.code(for: key) == KeyCodes.code(for: "return") || ["m", "j"].contains(key) && parts.dropLast().contains { KeyCodes.modifier($0) == .maskControl }
    }

    /// Sentient requests could be typed twice if Claude tried again, and only Aurafall itself can turn on away mode; the rest are safe to repeat.
    var claudeCanRetry: Bool { switch self { case .askSentient, .away: false; default: true } }

    /// Scrolling and tabs show their own result; announcing each one would only slow down the next command.
    var isSpoken: Bool { switch self { case .scroll, .press, .type, .clickHere, .otherWindow: false; default: true } }

    var label: String {
        switch self {
        case .openApp(let name): "Opening \(name)"
        case .openURL: "Opening page"
        case .askSentient: "Asking Sentient"
        case .scroll: "Scrolling"
        case .press: "Pressing keys"
        case .type: "Typing"
        case .clickHere: "Clicking"
        case .otherWindow: "Switching window"
        case .away(let on): on ? "Turning on away mode" : "Turning off away mode"
        }
    }
}
