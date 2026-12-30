import AppKit

/// A request Claude carried out with one fixed list of steps, so the same words can be done again at once, without Claude.
struct Routine {
    let request: String, steps: [[String: Any]], say: String
    /// The request the steps were made for. What it opens belongs to them, also once the user has given them another phrase.
    let source: String

    private static let openers: Set<String> = ["open_app", "activate_app", "open_url", "browser_navigate", "window_action"]
    private static let repeatable = openers.union(["press_keys", "type_text", "wait", "set_status"])
    /// Words that point at something said or shown just then, which will be something else next time.
    private static let pointing = #"\b(?:this|that|these|those|here|same|again|another|other|instead)\b|[这那再又另呢嗰]|头先|啱啱|同样|一样|其他|其它|别的|刚才|上次"#
    /// Things Claude should look at every time.
    private static let risky = #"\b(?:rm|sudo|delete|drop|reset|commit|push|publish|deploy|merge|kill)\b|删|提交|推送|发布|部署|合并|重置|发送|发俾|发畀|寄"#

    init(request: String, steps: [[String: Any]], say: String, source: String? = nil) { (self.request, self.steps, self.say, self.source) = (request, steps, say, source ?? request) }

    /// Claude judges whether steps can be repeated; these rules catch what it may overlook.
    @MainActor var isSafe: Bool {
        let tools = steps.map { $0["tool"] as? String ?? "" }
        guard let first = tools.first, tools.allSatisfy(Self.repeatable.contains), steps.count <= Tools.maxSteps, !Self.isPointing(request), source == request || !Self.isPointing(source) else { return false }
        // Otherwise it would act on whatever happens to be in front.
        guard Self.openers.contains(first) || QuickRoute.firstApp(in: source, appNamed: AppControl.installedName) != nil else { return false }
        return !steps.contains { step in
            (step["args"] as? [String: Any] ?? [:]).values.contains { ($0 as? String).map { Self.matches(Self.risky, $0) } ?? false }
        }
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
            let args = step["args"] as? [String: Any] ?? [:]
            return (args["text"] as? String)?.contains(where: \.isNewline) == true || (args["keys"] as? String).map(QuickRoute.isReturn) == true
        }
    }

    static func isPointing(_ text: String) -> Bool { matches(pointing, text) }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Letters and digits only, so punctuation and "please" don't matter.
    static func words(_ request: String) -> String {
        QuickRoute.core(request).lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// Window and browser operations with implicit targets are only valid in
    /// the same foreground app. Revalidate old records against today's rules.
    var dependsOnFront: Bool {
        for step in steps {
            let args = step["args"] as? [String: Any]
            switch step["tool"] as? String {
            case "open_app", "activate_app": return false
            case "window_action": return (args?["app"] as? String)?.isEmpty != false
            case "browser_navigate": return (args?["browser"] as? String)?.isEmpty != false
            case "open_url": return true
            default: continue
            }
        }
        return false
    }

    // MARK: The saved ones, see `SavedRoutines`

    @MainActor static var count: Int { SavedRoutines.shared.all.count }
    @MainActor static func find(_ request: String) -> Routine? { SavedRoutines.shared.with(words(request))?.routine(for: request) }
    @MainActor static func replay(_ request: String) -> Routine? { SavedRoutines.shared.replay(request) }
    @MainActor static func learn(_ routine: Routine, front: String? = nil) { SavedRoutines.shared.learn(routine, front: front) }
    @MainActor static func forget(_ request: String) { SavedRoutines.shared.forget(words(request)) }
    @MainActor static func forgetAll() { SavedRoutines.shared.forgetAll() }
}
