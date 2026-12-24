import AppKit

/// Requests simple enough to run at once, without a round trip to Claude.
/// Only whole-sentence matches count, so "open Notes and write a list" still goes to Claude.
enum QuickRoute: Equatable {
    case openApp(String), openURL(URL), askSentient(String)

    private static let sentientName = #"(?:os\s+)?senti(?:ent|ant|nel|nal)(?:\s+os)?"#
    private static let webEndings = "com|org|net|io|ai|dev|app|edu|gov|co|me|tv"

    /// `appNamed` returns the installed app's name for an exact, case-insensitive match.
    static func parse(_ text: String, appNamed: (String) -> String?) -> QuickRoute? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let task = capture(#"^(?:(?:please|hey|ok)\s+)?(?:ask|tell|have|get|use)\s+"# + sentientName + #"\s+(?:to\s+)?(\S.*)$"#, s)
            ?? capture("^" + sentientName + #"\s*[,:]\s*(\S.*)$"#, s) { return .askSentient(task) }
        guard let raw = capture(#"^(?:please\s+)?(?:open|launch|go\s+to|switch\s+to)\s+(?:the\s+)?(.+?)(?:\s+app)?(?:\s+please)?[.!]?$"#, s) else { return nil }
        if capture("^(" + sentientName + ")$", raw) != nil { return .openApp(Sentient.appName) }
        if let app = appNamed(raw) { return .openApp(app) }
        guard capture(#"^((?:https?://)?(?:[a-z0-9-]+\.)+(?:"# + webEndings + #")(?:/\S*)?)$"#, raw) != nil else { return nil }
        return URL(string: raw.contains("://") ? raw : "https://" + raw).map(QuickRoute.openURL)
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
        }
    }

    var label: String {
        switch self {
        case .openApp(let name): "Opening \(name)"
        case .openURL: "Opening page"
        case .askSentient: "Asking Sentient"
        }
    }
}
