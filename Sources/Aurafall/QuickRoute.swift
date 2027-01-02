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
    case window(AppControl.Arrangement, app: String?)   // nil = the front app
    case stayAwake(StayAwakeRequest)
    case pressNamed(String)

    private static let sentientName = #"(?:os\s+)?senti(?:ent|ant|nel|nal)(?:\s+os)?"#
    private static let webEndings = "com|org|net|io|ai|dev|app|edu|gov|co|me|tv"
    private static let lead = #"^(?:(?:um+|uh+|ok(?:ay)?|hey|aura\s?fall|now|so|please|just|(?:can|could|would|will)\s+you|i\s+want(?:\s+you)?\s+to|i\s+need\s+you\s+to|let'?s)[\s,]+)+"#
    private static let trail = #"(?:[\s,]+(?:please|for\s+me|now|thanks|thank\s+you))*[\s,.!?]*$"#
    private static let go = #"(?:go|switch|change|move|jump)(?:\s+over)?\s+to\s+"#
    static let sites = [
        "youtube": "https://www.youtube.com", "gmail": "https://mail.google.com", "google": "https://www.google.com",
        "github": "https://github.com", "chatgpt": "https://chatgpt.com", "claude": "https://claude.ai",
        "vercel": "https://vercel.com/dashboard", "supabase": "https://supabase.com/dashboard", "stack overflow": "https://stackoverflow.com", "npm": "https://www.npmjs.com",
        "google docs": "https://docs.google.com", "google drive": "https://drive.google.com", "google calendar": "https://calendar.google.com",
    ]

    // Exact, context-free phrases only. Never cache a plan or an app lookup.
    private static let direct: [String: QuickRoute] = {
        var commands: [String: QuickRoute] = [
            "scroll down": .scroll(ComputerControl.pageScroll), "scroll up": .scroll(-ComputerControl.pageScroll),
            "zoom in": .press("cmd+=", done: "Zoomed in."), "zoom out": .press("cmd+-", done: "Zoomed out."),
            "undo": .press("cmd+z", done: "Undid that."), "redo": .press("cmd+shift+z", done: "Redid that."),
            "click": .clickHere(.left, count: 1), "double click": .clickHere(.left, count: 2),
            "right click": .clickHere(.right, count: 1),
            "select all": .press("cmd+a", done: "Selected all."),
            "copy selection": .press("cmd+c", done: "Copied selection."),
            "copy the selection": .press("cmd+c", done: "Copied selection.")
        ]
        for (number, word) in [(2, "two"), (3, "three"), (4, "four"), (5, "five")] {
            for n in [String(number), word] {
                commands["scroll down \(n) pages"] = .scroll(number * ComputerControl.pageScroll)
                commands["scroll up \(n) pages"] = .scroll(-number * ComputerControl.pageScroll)
            }
        }
        return commands
    }()
    private static let browserCommands: [String: QuickRoute] = [
        "next tab": .press("ctrl+tab", done: "Next tab."),
        "previous tab": .press("ctrl+shift+tab", done: "Previous tab."),
        "new tab": .press("cmd+t", done: "New tab."),
        "go back": .press("cmd+[", done: "Went back."),
        "go forward": .press("cmd+]", done: "Went forward."),
        "reload": .press("cmd+r", done: "Reloaded."),
        "find on this page": .press("cmd+f", done: "Opened find."),
        "focus address bar": .press("cmd+l", done: "Focused address bar."),
        "focus the address bar": .press("cmd+l", done: "Focused address bar."),
        "reopen closed tab": .press("cmd+shift+t", done: "Reopened tab."),
        "reopen the last closed tab": .press("cmd+shift+t", done: "Reopened tab."),
        "find next": .press("cmd+g", done: "Next match."),
        "find previous": .press("cmd+shift+g", done: "Previous match."),
        "reset zoom": .press("cmd+0", done: "Reset zoom."),
        "open a new window": .press("cmd+n", done: "New window."),
        "close tab": .press("cmd+w", done: "Closed the tab.")
    ]

    private static func exact(_ text: String, browser: Bool) -> QuickRoute? {
        guard text.utf8.prefix(33).count <= 32 else { return nil }
        let key = text.lowercased()
        return direct[key] ?? (browser ? browserCommands[key] : nil)
    }

    /// An explicit dictation owns the remainder, including punctuation and words
    /// such as "and press return". An empty value means the speaker hasn't begun.
    private static let marker = #"(?:please\h+)?(?:dictate|type\h+exactly|type\h+this(?=\h*:))(?=\h|[:,]|\.(?:\h|$)|$)\h*(?:[:,]|\.(?=\h|$))?\h*"#
    private static let literalPrefix = try! NSRegularExpression(pattern: #"^\h*"# + marker, options: .caseInsensitive)
    // Recognition runs before the wake phrase is removed. Don't rewrite the body as app names.
    static func isSpokenDictation(_ text: String) -> Bool {
        if dictation(text) != nil { return true }
        guard let first = text.first, "HhOoYy".contains(first) || first.isWhitespace else { return false }
        return matches(#"^\s*(?:hi|hey|hello|hiya|high|ok|okay|yo)[\s,]+(?:[\p{L}’']+[\s,!.]+){1,3}"# + marker, text)
    }

    static func dictation(_ text: String) -> Substring? {
        guard let first = text.first, "DdTtPp".contains(first) || first.isWhitespace,
              let match = literalPrefix.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return text[range.upperBound...]
    }

    /// `appNamed` returns the installed app's name for an exact, case-insensitive match.
    static func parse(_ text: String, inBrowser: Bool = false, lastScroll: Int? = nil, appNamed: (String) -> String?) -> QuickRoute? {
        if let words = dictation(text) {
            guard !words.isEmpty, !words.unicodeScalars.contains(where: { $0.value < 32 || CharacterSet.newlines.contains($0) }) else { return nil }
            return .type(String(words))
        }
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let route = exact(whole, browser: inBrowser) { return route }
        if let task = capture(#"^(?:(?:please|hey|ok)\s+)?(?:ask|tell|have|get|use)\s+"# + sentientName + #"\s+(?:to\s+)?(\S.*)$"#, whole)
            ?? capture("^" + sentientName + #"\s*[,:]\s*(\S.*)$"#, whole) { return .askSentient(task) }
        let s = core(whole)
        if s != whole, let route = exact(s, browser: inBrowser) { return route }
        // These verbs have disjoint grammars. Preserve browser precedence for "open a new tab".
        // Leave any unrecognized or ambiguous prefix on the full parser.
        if let boundary = s.firstIndex(of: " ") {
            switch s[..<boundary].lowercased() {
            case "open":
                if inBrowser && matches(#"^open\s+(?:(?:an?\s+|the\s+)?new\s+ta[bg]|(?:the\s+)?find(?:\s+bar)?)$"#, s) {
                    return move(s, inBrowser: true, appNamed: appNamed)
                }
                return open(s, appNamed: appNamed)
            case "find", "scroll":
                return move(s, inBrowser: inBrowser, appNamed: appNamed) ?? (lastScroll == nil ? nil : input(s, lastScroll: lastScroll))
            case "press", "hit", "type":
                return input(s, lastScroll: lastScroll)
            default: break
            }
        }
        return away(s) ?? move(s, inBrowser: inBrowser, appNamed: appNamed) ?? input(s, lastScroll: lastScroll) ?? open(s, appNamed: appNamed)
            ?? arrange(s, inBrowser: inBrowser, appNamed: appNamed)
    }

    /// The request without the "hey, can you" and "please" around it.
    static func core(_ text: String) -> String {
        removing(trail, from: removing(lead, from: text))
    }

    /// What "click …" names. Not part of `chain`, as it takes a look at the window to know whether there is such a thing. "Now" stays, as in "Not now".
    static func named(_ text: String) -> String? {
        capture(#"^(?:click|press|hit|tap)(?:\s+on)?\s+(?:the\s+)?(\S.*?)(?:[\s,]+(?:please|for\s+me|thanks|thank\s+you))*[\s,.!?]*$"#, removing(lead, from: text))
            .flatMap { (2...60).contains($0.count) ? $0 : nil }
    }

    private static func removing(_ pattern: String, from s: String) -> String {
        expression(pattern)?.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "") ?? s
    }

    private static let joints = #"\s*[,.;]?\s+(?:(?:and\s+then|and\s+after\s+that|after\s+that|then|and)[\s,]+)|\s*[,;]\s+"#
    private static func parts(_ text: String) -> [String] {
        // Skip quoted spans so a literal "and", comma or semicolon cannot start an action.
        let s = removing(lead, from: text)
        guard let re = expression(#""[^"]*"|“[^”]*”|("# + joints + ")") else { return [] }
        var parts = [String](), start = s.startIndex
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) where m.range(at: 1).location != NSNotFound {
            guard let range = Range(m.range, in: s) else { return [] }
            let part = s[start..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            guard !part.isEmpty else { return [] }
            parts.append(part)
            start = range.upperBound
        }
        let last = s[start...].trimmingCharacters(in: .whitespaces)
        return last.isEmpty ? [] : parts + [last]
    }

    /// Everything asked for, in order, if each part is simple enough; else nil and Claude does all of it.
    static func chain(_ text: String, inBrowser: Bool = false, lastScroll: Int? = nil, appNamed: (String) -> String?) -> [QuickRoute]? {
        if let one = parse(text, inBrowser: inBrowser, lastScroll: lastScroll, appNamed: appNamed) { return [one] }
        guard dictation(text) == nil else { return nil }
        if let pair = sideBySide(text, appNamed: appNamed) { return pair }
        let parts = parts(text)
        guard parts.count > 1 else { return nil }
        var routes: [QuickRoute] = [], inBrowser = inBrowser
        for part in parts {
            // A nested dictation has no safe delimiter for subsequent actions.
            guard dictation(part) == nil else { return nil }
            var route = parse(part, inBrowser: inBrowser, appNamed: appNamed)
            if route == nil, case .openApp = routes.last { route = parse("open " + part, appNamed: appNamed) }   // "open Cursor and Terminal"
            if route == nil, case .window = routes.last { route = parse("put " + part, appNamed: appNamed) }    // "put Cursor on the left and Chrome on the right"
            switch route {
            case nil, .askSentient: return nil
            case .openURL: inBrowser = true
            case .openApp(let name), .window(_, app: let name?): inBrowser = Browser.allCases.contains { $0.name == name }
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
        guard dictation(text) == nil else { return nil }
        let parts = parts(text)
        guard let first = parts.first else { return nil }
        if parts.count > 1 || soFar, case .openApp(let app) = parse(first, appNamed: appNamed) { return app }
        if parts.count > 1 || soFar, let app = capture(#"^in\s+(?:the\s+)?(.+)$"#, first).flatMap(appNamed) { return app }
        return (capture(#"^in\s+(?:the\s+)?(\S+(?:\s+\S+){0,2}?)\s+(?:"# + doing + #")\b"#, first)
            ?? capture("^(?:" + doing + #")\b.*\sin\s+(?:the\s+)?(.+)$"#, first)).flatMap(appNamed)
    }

    /// The apps and well-known sites a longer request starts with, as in "open Chrome, go to YouTube and…": they can be opened while the user is still talking.
    /// `soFar` as for `firstApp`. A site always needs something after its name: "go to YouTube" may become "go to YouTube Music", and each would get a tab.
    /// `arranging`: also the windows it puts side by side first, once all of it has been heard.
    static func openings(in text: String, soFar: Bool = false, arranging: Bool = false, appNamed: (String) -> String?) -> [QuickRoute] {
        guard dictation(text) == nil else { return [] }
        let parts = parts(text)
        var found: [QuickRoute] = []
        for (i, part) in parts.enumerated() {
            if dictation(part) != nil { return found }
            let hasMore = i + 1 < parts.count
            var route = parse(part, appNamed: appNamed)
            if route == nil, case .openApp = found.last { route = parse("open " + part, appNamed: appNamed) }
            if route == nil, case .window = found.last { route = parse("put " + part, appNamed: appNamed) }
            switch route {
            case .window(_, app: _?) where arranging && hasMore: found.append(route!)
            case .openApp where hasMore || soFar: found.append(route!)
            case .openURL(let url) where hasMore && (url.host() == "localhost" || sites.values.contains(url.absoluteString)): found.append(route!)
            default: return found.isEmpty ? firstApp(in: text, soFar: soFar, appNamed: appNamed).map { [.openApp($0)] } ?? [] : found
            }
        }
        return found
    }

    /// The app that "ask ChatGPT what…" or "tell the team on Slack that…" is for. Not while they are still talking: Claude needs a picture of what they were looking at.
    static func chatApp(in text: String, appNamed: (String) -> String?) -> String? {
        let s = core(text)
        guard !matches(#"\b(?:this|these|those|here|page|screen)\b"#, s) else { return nil }   // Claude may have to read more of it
        // Not "ask ChatGPT in Chrome…", nor "write an email about the party on Slack".
        return (capture(#"^ask\s+(chat\s?gpt)\s+(?!(?:in|on|with|using|via|through|from)\b)\S+\s+\S"#, s)
            ?? capture(#"^(?:tell|message|ask|let|write|send|post|reply)\b(?:(?!\b(?:about|e-?mails?|notes?)\b).)*?\s(?:on|in)\s+(slack|discord|whatsapp|telegram|messages|teams)\b"#, s)).flatMap(appNamed)
    }

    /// "Check on Vercel whether…": it begins by looking something up elsewhere, so where that is can be opened before the rest is said.
    static func looksUp(_ text: String) -> Bool {
        let s = core(text)
        return matches(#"^(?:go\s+(?:and\s+)?)?(?:check|look|find|search|see|read|compare)\b"#, s) && !matches(#"\b(?:this|these|here)\b"#, s)
    }

    var isSite: Bool { if case .openURL = self { true } else { false } }
    /// Which kind of step it is, and nothing of what is in it.
    var name: String { Mirror(reflecting: self).children.first?.label ?? "\(self)" }

    /// The app or site this opens.
    var place: String? {
        switch self {
        case .openApp(let name): name
        case .openURL(let url): url.host() ?? url.absoluteString
        default: nil
        }
    }
    /// Where this puts an app's window: "Cursor on the left".
    var placing: String? { if case .window(let side, app: let app?) = self { "\(app) on the \(side == .left ? "left" : "right")" } else { nil } }
    /// The same as people call it: "Instagram".
    var placeName: String? { if case .openURL(let url) = self { url.host().map(Routine.siteName) } else { place } }

    /// "I'm leaving, keep working" and everything about staying awake.
    private static func away(_ s: String) -> QuickRoute? {
        if let request = StayAwakeRequest.parse(s) { return .stayAwake(request) }
        let leaving = #"i(?:['’]?m|\s+am)\s+(?:leaving|heading\s+out|going\s+out|stepping\s+out)(?:\s+now)?"#, gone = #"i(?:['’]?m|\s+am)\s+(?:away|gone|out|back)"#
        if matches("^(?:" + leaving + #"[\s,.;]+(?:(?:and|but|so)\s+)?(?:please\s+)?)?keep\s+(?:working|going|running)(?:\s+(?:while|until|till)\s+"# + gone + ")?$", s),
           matches(leaving + "|" + gone, s) { return .stayAwake(.init(kind: .away)) }
        return nil
    }

    /// The window in front, or an app's place on the screen.
    private static func arrange(_ s: String, inBrowser: Bool, appNamed: (String) -> String?) -> QuickRoute? {
        let fullScreen = #"full[\s-]?screen(?:\s+mode)?"#, thisWindow = #"(?:the|this|my)\s+window"#
        if matches(#"^minimi[sz]e(?:\s+(?:it|this|that|"# + thisWindow + "))?$", s) { return .window(.minimized, app: nil) }
        if matches(#"^(?:make|put)\s+"# + thisWindow + #"\s+(?:in(?:to)?\s+)?"# + fullScreen + "$", s) { return .window(.fullScreen, app: nil) }
        // In a browser this may be about the video on the page, and "save" about a form.
        if !inBrowser {
            if matches(#"^(?:(?:go|enter|switch)\s+(?:(?:to|into)\s+)?|(?:make|put)\s+(?:it|this)\s+(?:in(?:to)?\s+)?)?"# + fullScreen + "$", s) { return .window(.fullScreen, app: nil) }
            if matches(#"^(?:exit|leave)\s+"# + fullScreen + "$", s) { return .window(.notFullScreen, app: nil) }
            if matches(#"^save(?:\s+(?:(?:the|this|my)\s+)?(?:file|document))?$"#, s) { return .press("cmd+s", done: "Pressed command S.") }
        }
        let side = #"\s+(?:on|to)\s+(?:the\s+)?(left|right)(?:\s+(?:side|half))?(?:\s+of\s+(?:the|my)\s+screen)?$"#
        guard let end = capture(side, s)?.lowercased() else { return nil }
        let place: AppControl.Arrangement = end == "left" ? .left : .right
        if matches(#"^(?:put|move)\s+"# + thisWindow + side, s) { return .window(place, app: nil) }
        return capture(#"^(?:put|move)\s+(?:the\s+)?(.+?)(?:\s+window)?"# + side, s).flatMap(appNamed).map { .window(place, app: $0) }
    }

    /// "Put Cursor and Chrome side by side."
    private static func sideBySide(_ text: String, appNamed: (String) -> String?) -> [QuickRoute]? {
        let s = core(text), verb = #"^(?:put|open|show)\s+(?:the\s+)?"#, end = #"(?:\s+(?:apps|windows))?\s+(?:side\s+by\s+side|next\s+to\s+each\s+other)$"#
        guard let left = capture(verb + #"(.+?)\s+and\s+.+?"# + end, s).flatMap(appNamed),
              let right = capture(verb + #".+?\s+and\s+(?:the\s+)?(.+?)"# + end, s).flatMap(appNamed), left != right else { return nil }
        return [.window(.left, app: left), .window(.right, app: right)]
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
            (#"paste(?:\s+(?:it|that|this))?(?:\s+here)?"#, "cmd+v", "Pasted."),
        ] where matches("^(?:\(pattern))$", s) { return .press(keys, done: done) }
        if let said = capture(#"^(?:press|hit)\s+(?:the\s+)?(.+?)(?:\s+key)?$"#, s), let keys = keyCombo(said) { return .press(keys, done: "Pressed \(keys).") }
        if let kind = capture(#"^((?:(?:double|right|left)[\s-]+)?click)(?:\s+(?:here|there|it|that|this))?$"#, s)?.lowercased() {
            return .clickHere(kind.hasPrefix("right") ? .right : .left, count: kind.hasPrefix("double") ? 2 : 1)
        }
        if let quoted = capture(#"^type\s+"([^"]+)"$"#, s) ?? capture(#"^type\s+“([^”]+)”$"#, s) { return .type(quoted) }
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
            (#"close\s+(?:(?:the|this|that)\s+)?(?:current\s+)?tab"#, "cmd+w", "Closed the tab."),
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
        for (pattern, page, field) in [
            (#"^(?:search\s+(?:google|the\s+web|online)\s+for|google\s+search(?:\s+for)?)\s+(.+)$"#, "https://www.google.com/search", "q"),
            (#"^(?:search\s+(?:on\s+)?you\s?tube\s+for|you\s?tube\s+search(?:\s+for)?)\s+(.+)$"#, "https://www.youtube.com/results", "search_query"),
            (#"^(?:search\s+for|look\s+up)\s+(.+)\s+on\s+you\s?tube$"#, "https://www.youtube.com/results", "search_query"),
        ] {
            guard let query = capture(pattern, s), !matches(#"\b(?:and|then)\b"#, query) else { continue }   // "… and open the first one" is more than a search
            var url = URLComponents(string: page)!
            url.queryItems = [URLQueryItem(name: field, value: query)]
            // Form-style query parsers read a raw plus as a space (e.g. C++).
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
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
        expression(pattern)?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static let expressions: NSCache<NSString, NSRegularExpression> = {
        let cache = NSCache<NSString, NSRegularExpression>()
        cache.countLimit = 128
        return cache
    }()

    private static func expression(_ pattern: String) -> NSRegularExpression? {
        if let hit = expressions.object(forKey: pattern as NSString) { return hit }
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return nil }
        expressions.setObject(re, forKey: pattern as NSString)
        return re
    }

    /// `orEmpty`: a match whose group is missing counts as "".
    private static func capture(_ pattern: String, _ s: String, orEmpty: Bool = false) -> String? {
        guard let re = expression(pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return Range(m.range(at: 1), in: s).map { String(s[$0]) } ?? (orEmpty ? "" : nil)
    }

    /// Does it and returns the line to show the user.
    @MainActor func run() async throws -> String {
        if case .openURL(let url) = self, let told = try await TabReuse.open(url, request: Session.shared.currentRequest, mayAsk: false) { return told.hasPrefix("Reused") ? "Went to your \(TabReuse.name(of: url)) tab." : "Opened \(TabReuse.name(of: url))." }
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
            // A browser may have lost focus since the chain was planned.
            // An explicit "press cmd+l" remains valid in other applications.
            if Self.browserCommands.values.contains(self), !Browser.isFront {
                throw ToolError.invalid("Stopped because the browser is no longer in front.")
            }
            try ComputerControl.shared.press(keys)
            return done
        case .type(let text):
            try AX.ensureTrusted()
            return try await Typist().type(text) == .doubtful ? "I typed it, but the text box doesn't show all of it." : "Typed it."
        case .clickHere(let button, let count):
            try await ComputerControl.shared.clickHere(button, count: count)
            return "Clicked."
        case .otherWindow(let app):
            return try await AppControl.otherWindow(of: try AppControl.find(app))
        case .window(let arrangement, let app):
            if let app { try await AppControl.open(app) }
            return try await AppControl.arrange(try AppControl.find(app), arrangement)
        case .stayAwake(let request):
            return try request.carryOut()
        case .pressNamed(let name):
            try await PressByName.press(name)
            return "Clicked."
        }
    }

    /// What to ask first when a phone wants this: it starts, sends or runs something, which whoever holds the phone may not be able to see. nil: just do it.
    func needsYes(_ language: Language) -> String? {
        let isChinese = language.isChinese
        switch self {
        case .askSentient(let task): return Sentient.confirmation(task, language)
        case .press(let keys, _) where Self.isReturn(keys): return isChinese ? "在最前面的窗口里按 \(keys)" : "press \(keys) in the window in front"
        case .type(let text) where text.contains(where: \.isNewline): return (isChinese ? "输入并按回车：" : "type this and press return: ") + text.prefix(120)
        default: return nil
        }
    }
    /// What is typed may be anything, so Return counts as sending.
    func confirmKinds(_ what: String) -> Set<ConfirmKind> {
        if case .askSentient(let task) = self { return ConfirmKind.all(claimed: .agents, in: task) }
        return ConfirmKind.all(claimed: .sending, in: what)
    }
    /// With any modifiers, as ⌘⏎ sends too; to a terminal ⌃M and ⌃J are the same key.
    static func isReturn(_ keys: String) -> Bool {
        let parts = keys.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last else { return false }
        return KeyCodes.code(for: key) == KeyCodes.code(for: "return") || ["m", "j"].contains(key) && parts.dropLast().contains { KeyCodes.modifier($0) == .maskControl }
    }

    /// Sentient requests could be typed twice if Claude tried again, and only Aurafall itself can leave the Mac on with nobody there; the rest are safe to repeat.
    var claudeCanRetry: Bool { switch self { case .askSentient, .stayAwake: false; default: true } }

    /// Scrolling and tabs show their own result; announcing each one would only slow down the next command.
    var isSpoken: Bool { switch self { case .scroll, .press, .type, .clickHere, .otherWindow, .window, .pressNamed: false; default: true } }

    var label: String {
        switch self {
        case .openApp(let name): "Opening \(name)"
        case .openURL: "Opening page"
        case .askSentient: "Asking Sentient"
        case .scroll: "Scrolling"
        case .press: "Pressing keys"
        case .type: "Typing"
        case .clickHere, .pressNamed: "Clicking"
        case .otherWindow: "Switching window"
        case .window: "Arranging windows"
        case .stayAwake(let request): request.kind == .off ? "Letting your Mac sleep" : "Keeping your Mac awake"
        }
    }
}
