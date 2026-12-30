import AppKit

/// A request Claude carried out with one fixed list of steps, so the same words can be done again at once, without Claude.
struct Routine {
    let request: String, steps: [[String: Any]], say: String
    /// The request the steps were made for. What it opens belongs to them, also once the user has given them another phrase.
    let source: String

    static let openers: Set<String> = ["open_app", "activate_app", "open_url", "browser_navigate", "window_action"]
    private static let repeatable = openers.union(["press_keys", "type_text", "wait", "set_status", "menu_select", PressWhenShown.toolName, confirming])
    static let confirming = "confirm_action"
    /// Nothing about these is ever kept.
    private static let secret = #"\b(?:pass ?(?:word|code|phrase|key)s?|pin(?: code)?|cvv|otp|(?:security|verification|login|backup|2fa|one[- ]time) codes?|private key|seed phrase|api key)\b|密码|口令|验证码|校验码|私钥"#
    /// Words that point at something said or shown just then, which will be something else next time.
    private static let pointing = #"\b(?:this|that|these|those|here|same|again|another|other|instead)\b|[这那再又另呢嗰]|头先|啱啱|同样|一样|其他|其它|别的|刚才|上次"#
    /// Things Claude should look at every time.
    private static let risky = #"\b(?:rm|sudo|delete|drop|reset|commit|push|publish|deploy|merge|kill)\b|删|提交|推送|发布|部署|合并|重置|发送|发俾|发畀|寄"#

    init(request: String, steps: [[String: Any]], say: String, source: String? = nil) { (self.request, self.steps, self.say, self.source) = (request, steps, say, source ?? request) }

    /// Claude judges whether steps can be repeated; these rules catch what it may overlook.
    @MainActor var isSafe: Bool {
        let tools = steps.map { $0["tool"] as? String ?? "" }
        guard let first = tools.first, tools.allSatisfy(Self.repeatable.contains), steps.count <= Self.mostSteps, !Self.isPointing(request), source == request || !Self.isPointing(source) else { return false }
        guard !Self.matches(Self.secret, request), !Self.matches(Self.secret, source) else { return false }
        // Otherwise it would act on whatever happens to be in front.
        guard Self.openers.contains(first) || QuickRoute.firstApp(in: source, appNamed: AppControl.installedName) != nil || !QuickRoute.openings(in: source, appNamed: AppControl.installedName).isEmpty else { return false }
        return steps.allSatisfy { step in
            let args = step["args"] as? [String: Any] ?? [:], tool = step["tool"] as? String
            guard tool == Self.confirming else { return Self.isHarmless(tool, args) }
            // Only messages. Paying, deleting and the like are looked at by Claude each time.
            guard args["kind"] as? String == ConfirmKind.sending.rawValue, let inner = args["steps"] as? [[String: Any]], !inner.isEmpty, inner.count <= Tools.maxSteps else { return false }
            return inner.allSatisfy { ["press_keys", "type_text", "wait", PressWhenShown.toolName].contains($0["tool"] as? String ?? "") && Self.isHarmless($0["tool"] as? String, $0["args"] as? [String: Any] ?? [:], isApproved: true) }
        }
    }
    /// It may have taken more than one go, so more than fit in one.
    static let mostSteps = 40

    @MainActor private static func isHarmless(_ tool: String?, _ args: [String: Any], isApproved: Bool = false) -> Bool {
        if tool == PressWhenShown.toolName {   // "Send" may only be pressed after a yes, or what the user has chosen instead of one
            guard let name = args["name"] as? String, isApproved || !name.split(separator: "|").contains(where: { PressWhenShown.isRisky(PressWhenShown.plain(String($0))) }) else { return false }
            if isApproved { return true }
        }
        if tool == "menu_select", (args["path"] as? [String] ?? []).contains(where: { PressWhenShown.isRisky(PressWhenShown.plain($0)) }) { return false }
        let texts = args.values.flatMap { ($0 as? String).map { [$0] } ?? $0 as? [String] ?? [] }
        return !texts.contains { matches(risky, $0) }
    }

    /// More words would make it another request: "search YouTube for Messi… goals", or a message that goes on. So the usual pause counts.
    @MainActor func isWhole(_ text: String) -> Bool { !sends && SavedRoutines.shared.find(text).map { $0.saved.blanks == 0 } != false }
    /// It sends something, once that is confirmed.
    var sends: Bool { steps.contains { $0["tool"] as? String == Self.confirming } }
    /// What it opens, in one or two words: the app, or the website.
    @MainActor var about: String {
        if let place = QuickRoute.openings(in: source, appNamed: AppControl.installedName).last?.placeName { return place }
        var found = ""
        for step in steps {
            let args = step["args"] as? [String: Any] ?? [:]
            if let url = args["url"] as? String, let host = URL(string: url.contains("://") ? url : "https://" + url)?.host() { found = Self.siteName(host) }
            else if ["open_app", "activate_app"].contains(step["tool"] as? String), let name = (args["name"] ?? args["app"]) as? String { found = Self.appName(name) }
        }
        return found
    }
    static func siteName(_ host: String) -> String {
        let host = RuleKey.bare(host)
        if let known = ["mail.google.com": "Gmail", "drive.google.com": "Google Drive", "docs.google.com": "Google Docs", "maps.google.com": "Google Maps", "calendar.google.com": "Google Calendar", "x.com": "X", "youtube.com": "YouTube", "github.com": "GitHub", "linkedin.com": "LinkedIn", "chatgpt.com": "ChatGPT"][host] { return known }
        let parts = host.split(separator: "."), isDouble = parts.count > 2 && ["co", "com", "org", "net", "edu", "gov"].contains(parts[parts.count - 2])
        guard parts.count > 1, Int(parts.last!) == nil else { return host }
        return parts[parts.count - (isDouble ? 3 : 2)].capitalized
    }

    /// Without opening the sites that Aurafall opens itself for this request, which would leave two tabs.
    func steps(besides opened: [QuickRoute]) -> [[String: Any]] {
        func bare(_ url: String) -> String { url.lowercased().trimmingCharacters(in: ["/"]) }
        let sites = opened.compactMap { if case .openURL(let url) = $0 { bare(url.absoluteString) } else { nil } }
        return steps.filter { $0["tool"] as? String != "open_url" || !sites.contains(bare(($0["args"] as? [String: Any])?["url"] as? String ?? "")) }
    }

    /// In a chat that sends, in a terminal it runs.
    var pressesReturn: Bool {
        steps.contains { step in
            guard step["tool"] as? String != Self.confirming else { return false }   // that is asked about
            let args = step["args"] as? [String: Any] ?? [:]
            return (args["text"] as? String)?.contains(where: \.isNewline) == true || (args["keys"] as? String).map(QuickRoute.isReturn) == true
        }
    }

    static func isPointing(_ text: String) -> Bool { matches(pointing, text) }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Letters and digits only, so punctuation and "please" don't matter, nor "uh" or that somebody began again: "go to my, uh, go to my Instagram".
    static func words(_ request: String) -> String {
        let all = plain(request).split(separator: " ").map(String.init)
        var words = all.compactMap(withoutFillers)
        if words.isEmpty { words = all }
        // Only what broke off in the middle and is then said in full. "Next page, next page" means it twice.
        var i = 0
        while i < words.count {
            let length = stride(from: (words.count - i - 1) / 2, to: 0, by: -1).first { n in
                words[i..<i + n] == words[i + n..<i + 2 * n] && i + 2 * n < words.count && unfinished.contains(words[i + n - 1])
            }
            if let length { words.removeSubrange(i..<i + length) } else { i += 1 }
        }
        return words.joined(separator: " ")
    }
    private static func plain(_ request: String) -> String {
        QuickRoute.core(request).lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
    private static let fillers: Set<String> = ["uh", "uhh", "um", "umm", "uhm", "er", "erm", "hmm", "hm", "mm", "mhm"], chineseFillers: Set<Character> = ["嗯", "呃", "额", "唔"]
    private static func withoutFillers(_ word: String) -> String? {
        if fillers.contains(word) { return nil }
        let rest = String(word.drop(while: chineseFillers.contains))
        return rest.isEmpty ? nil : rest
    }
    /// Nobody ends a request with these.
    private static let unfinished: Set<String> = ["to", "my", "the", "a", "an", "of", "in", "on", "at", "with", "for", "and", "from", "into", "your", "can", "you", "i", "want"]

    /// Window and browser operations with implicit targets are only valid in
    /// the same foreground app. Revalidate old records against today's rules.
    var dependsOnFront: Bool {
        for step in steps {
            let args = step["args"] as? [String: Any]
            switch step["tool"] as? String {
            case "open_app", "activate_app", "open_url": return false   // an address comes up in the usual browser, wherever they are
            case "window_action": return (args?["app"] as? String)?.isEmpty != false
            case "browser_navigate": return (args?["browser"] as? String)?.isEmpty != false
            default: continue
            }
        }
        return false
    }

    // MARK: The saved ones, see `SavedRoutines`

    @MainActor static var count: Int { SavedRoutines.shared.all.count }
    @MainActor static func find(_ request: String) -> Routine? { SavedRoutines.shared.with(words(request))?.routine(for: request) }
    @MainActor static func replay(_ request: String) -> Routine? { SavedRoutines.shared.replay(request) }
    @MainActor @discardableResult static func learn(_ routine: Routine, front: String? = nil) -> Bool { SavedRoutines.shared.learn(routine, front: front) }
    /// Only these words, if the routine has others too.
    @MainActor static func forget(_ request: String) { SavedRoutines.shared.forgetWording(words(request)) }
    @MainActor static func forgetAll() { SavedRoutines.shared.forgetAll() }
}
