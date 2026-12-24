import AppKit

/// Requests simple enough to run at once, without a round trip to Claude.
/// Only whole-sentence matches count, so "open Notes and write a list" still goes to Claude.
enum QuickRoute: Equatable {
    case openApp(String), openURL(URL), askSentient(String)
    case scroll(Int)                          // pixels, positive is down
    case press(String, done: String)
    case otherWindow(app: String?)            // nil = the front app

    private static let sentientName = #"(?:os\s+)?senti(?:ent|ant|nel|nal)(?:\s+os)?"#
    private static let webEndings = "com|org|net|io|ai|dev|app|edu|gov|co|me|tv"
    private static let lead = #"^(?:(?:um+|uh+|ok(?:ay)?|hey|freefall|now|so|please|just|(?:can|could|would|will)\s+you|i\s+want(?:\s+you)?\s+to|i\s+need\s+you\s+to|let'?s)[\s,]+)+"#
    private static let trail = #"(?:[\s,]+(?:please|for\s+me|now|thanks|thank\s+you))*[\s.!?]*$"#
    private static let go = #"(?:go|switch|change|move|jump)(?:\s+over)?\s+to\s+"#
    private static let sites = [
        "youtube": "https://www.youtube.com", "gmail": "https://mail.google.com", "google": "https://www.google.com",
        "github": "https://github.com", "chatgpt": "https://chatgpt.com", "claude": "https://claude.ai",
        "google docs": "https://docs.google.com", "google drive": "https://drive.google.com", "google calendar": "https://calendar.google.com",
    ]

    /// `appNamed` returns the installed app's name for an exact, case-insensitive match.
    static func parse(_ text: String, inBrowser: Bool = false, appNamed: (String) -> String?) -> QuickRoute? {
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let task = capture(#"^(?:(?:please|hey|ok)\s+)?(?:ask|tell|have|get|use)\s+"# + sentientName + #"\s+(?:to\s+)?(\S.*)$"#, whole)
            ?? capture("^" + sentientName + #"\s*[,:]\s*(\S.*)$"#, whole) { return .askSentient(task) }
        let s = whole.replacingOccurrences(of: lead, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: trail, with: "", options: [.regularExpression, .caseInsensitive])
        return move(s, inBrowser: inBrowser, appNamed: appNamed) ?? open(s, appNamed: appNamed)
    }

    /// Scrolling, tabs and windows. Tab and page shortcuts mean other things outside browsers, so there they go to Claude.
    private static func move(_ s: String, inBrowser: Bool, appNamed: (String) -> String?) -> QuickRoute? {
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
            (#"(?:open\s+)?(?:a\s+)?new\s+tab"#, "cmd+t", "New tab."),
            (#"go\s+back(?:\s+a\s+page)?|previous\s+page"#, "cmd+[", "Went back."),
            (#"go\s+forward(?:\s+a\s+page)?"#, "cmd+]", "Went forward."),
            (#"(?:refresh|reload)(?:\s+(?:the|this))?(?:\s+(?:page|tab))?"#, "cmd+r", "Reloaded."),
        ] where matches("^(?:\(pattern))$", s) { return .press(keys, done: done) }
        return nil
    }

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
        if let site = sites[raw.lowercased()] { return URL(string: site).map(QuickRoute.openURL) }
        guard matches(#"^(?:https?://)?(?:[a-z0-9-]+\.)+(?:"# + webEndings + #")(?:/\S*)?$"#, raw) else { return nil }
        return URL(string: raw.contains("://") ? raw : "https://" + raw).map(QuickRoute.openURL)
    }

    private static func matches(_ pattern: String, _ s: String) -> Bool {
        s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func capture(_ pattern: String, _ s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    /// Does it and returns the line to show the user.
    @MainActor func run() async throws -> String {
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
        case .otherWindow(let app):
            return try await AppControl.otherWindow(of: try AppControl.find(app))
        }
    }

    /// Sentient requests could be typed twice if Claude tried again; the rest are safe to repeat.
    var claudeCanRetry: Bool { if case .askSentient = self { false } else { true } }

    var label: String {
        switch self {
        case .openApp(let name): "Opening \(name)"
        case .openURL: "Opening page"
        case .askSentient: "Asking Sentient"
        case .scroll: "Scrolling"
        case .press: "Pressing keys"
        case .otherWindow: "Switching window"
        }
    }
}
