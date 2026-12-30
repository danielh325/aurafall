import AppKit

/// Uses a tab that is open already instead of opening one more, if the user has taught that. For every way a page gets opened: a quick command, a routine,
/// while the user is still talking, and by Claude. Sending, and everything else that needs a yes, is looked after elsewhere and stays as it is.
@MainActor
enum TabReuse {
    enum Wish: Equatable { case reuse, new }
    struct Tab: Equatable { let window: Int, index: Int; var isActive = false; let title: String, url: String }
    /// What the browser says about its tabs. Not being able to look isn't the same as there being none.
    enum Lookup: Equatable { case tabs([Tab]), blocked(String) }
    enum Plan: Equatable {
        /// `goesThere`: it shows another page of the site, so it has to go to the wanted one.
        case reuse(Tab, goesThere: Bool), open, ask([Tab])
    }

    nonisolated static func wish(in text: String) -> Wish? {
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        let new = #"\b(?:new|another|separate|fresh)\s+(?:\w+\s+)?tab\b|新(?:的)?标签"#
        if has(#"(?:\balways\b|\beven if\b|\beven when\b|总是|都).*(?:"# + new + ")|(?:" + new + #").*\beven (?:if|when)\b"#), !has(#"\b(?:instead of|rather than|don['’]?t|never|not)\b"#) { return .new }
        if has(#"\b(?:existing|same|matching|already[\s-]open(?:ed)?|open)\s+(?:\S+\s+){0,3}tabs?\b|\btabs?\b.{0,24}\b(?:already|is open|are open|that['’]?s open|exists?)\b|\breuse\b|\b(?:instead of|rather than|don['’]?t|do not|never|without)\b.{0,24}\bnew\s+(?:\w+\s+)?tab\b|已(?:经)?打开的.{0,8}标签|现有的?.{0,8}标签|别.{0,6}新(?:的)?标签"#),
           !has(#"\bopen (?:it |them |links? )?(?:in )?(?:a|the) (?:new|separate)"#) || has(#"\b(?:existing|already|reuse|instead of|rather than|don['’]?t|do not|never)\b"#) { return .reuse }
        return has(new) ? .new : nil
    }

    // MARK: Which tab

    nonisolated static func plan(for url: URL, among tabs: [Tab], namesSite: Bool, prefersInbox: Bool = false) -> Plan {
        guard let host = url.host().map(RuleKey.bare) else { return .open }
        func path(_ url: URL) -> String { url.path().lowercased().trimmingCharacters(in: ["/"]) }
        let wanted = path(url)
        let there: [(tab: Tab, path: String, query: String?)] = tabs.compactMap { tab in
            guard let url = URL(string: tab.url), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host().map(RuleKey.bare) == host else { return nil }
            return (tab, path(url), url.query())
        }
        func isInbox(_ path: String) -> Bool { path == "direct" || path.hasPrefix("direct/") }
        func isSignIn(_ path: String) -> Bool { path.contains("login") || path.contains("signin") }
        let usable = there.contains { !isSignIn($0.path) } ? there.filter { !isSignIn($0.path) } : there
        let same = usable.filter { $0.path == wanted && (url.query() == nil || $0.query == url.query()) }
        if !same.isEmpty, !(wanted.isEmpty && prefersInbox) { return pick(same.map(\.tab), goesThere: false) }
        if wanted.isEmpty, url.query() == nil {   // only the site was asked for, so any page of it will do
            let inbox = usable.filter { isInbox($0.path) }
            if prefersInbox, !inbox.isEmpty { return pick(inbox.map(\.tab), goesThere: false) }
            return pick(usable.map(\.tab), goesThere: false)
        }
        if wanted.hasPrefix("direct/inbox") {
            let inbox = usable.filter { isInbox($0.path) }
            if !inbox.isEmpty { return pick(inbox.map(\.tab), goesThere: false) }
        }
        // Another page of the site may be one the user still needs, unless they named the site.
        return namesSite ? pick(usable.map(\.tab), goesThere: true) : .open
    }

    /// Tabs of one window are signed in to the same account. Two windows may belong to two, and nothing shows which.
    nonisolated private static func pick(_ tabs: [Tab], goesThere: Bool) -> Plan {
        guard let first = tabs.first else { return .open }
        guard Set(tabs.map(\.window)).count == 1 else { return .ask(tabs) }
        return .reuse(tabs.first(where: \.isActive) ?? first, goesThere: goesThere)
    }

    /// Lines as `BrowserScript.quickTabs` writes them. A title may have a tab character in it.
    nonisolated static func read(_ list: String) -> [Tab] {
        list.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 3, let url = parts.last, let mark = parts[0].first else { return nil }
            let place = parts[0].dropFirst().split(separator: ".").compactMap { Int($0) }
            guard place.count == 2 else { return nil }
            return Tab(window: place[0], index: place[1], isActive: mark == "*", title: parts[1..<(parts.count - 1)].joined(separator: " "), url: String(url))
        }
    }

    /// Something that can't be read isn't the same as no tabs. A window without any, such as the browser's settings, may fail beside others.
    nonisolated static func lookup(_ list: String, of browser: Browser) -> Lookup {
        let tabs = read(list)
        return tabs.isEmpty && !list.allSatisfy(\.isWhitespace) ? .blocked("\(browser.name)’s tabs couldn't be read") : .tabs(tabs)
    }

    // MARK: Doing it

    /// The browser, so tests can play it.
    @MainActor struct Hands {
        /// The one pages open in. Nil if its tabs can't be looked at at all.
        var usual: @MainActor () -> Browser?
        var look: @MainActor (Browser) -> Lookup
        var show: @MainActor (Browser, Tab) throws -> Void
        var go: @MainActor (Browser, URL) throws -> Void
        /// Nil: in the usual browser.
        var open: @MainActor (URL, Browser?) async throws -> Void
        /// The address of the tab in front.
        var front: @MainActor (Browser) -> String?
        var pause: @MainActor () async -> Void
    }
    static var stub: Hands?   // tests
    private static var hands: Hands? { stub ?? (Tools.standIn == nil ? real : nil) }

    /// Opens the page the way the user taught. Returns what to tell Claude, or nil if nothing taught is about this page: then it is opened as always.
    /// `mayAsk`: false for a quick command and while the user is still talking. If there is something to ask, that goes to Claude, who gets here again.
    static func open(_ url: URL, in asked: Browser? = nil, request: String, mayAsk: Bool) async throws -> String? {
        guard let hands else { return nil }
        let browser = asked ?? hands.usual(), rules = TeachRules.shared, session = Session.shared
        guard let choice = rules.tab(for: url, in: browser, request: request) else { return nil }
        let site = name(of: url), isAlone = TaskScheduler.shared.isActing   // nobody can be asked then, so it opens a page as it would without the rule
        var wish = Wish.reuse, rule: TeachRule?, isNamed = false
        switch choice {
        case .wish(let w, let r, let named): (wish, rule, isNamed) = (w, r, named)
        case .disagree(let one, let other):
            if isAlone { return nil }
            guard mayAsk else { throw ToolError.failed("two of the user's rules disagree about this page") }
            let answer = await session.ask("Two of your rules disagree about \(site). Should I use a tab that's open, or open a new one?")
            session.phase = .acting("Opening page")
            guard let chosen = choose(answer) else { throw ToolError.failed("Not opened: the user's rules disagree (“\(one.text)” and “\(other.text)”), and their answer was: \(answer)") }
            (wish, isNamed) = (chosen, true)
        }
        func openOne(_ told: String) async throws -> String {
            try await hands.open(url, asked)
            session.showPreference(Interface.text(told, with: site))
            return told
        }
        if wish == .new { return try await openOne("Opened a new \(site) tab") }

        let prefersInbox = rule.map { RuleKey($0).topics.contains("message") } ?? false
        for attempt in 0..<2 {
            let end = Performance.span("TabLookup")
            let lookup = browser.map(hands.look) ?? .blocked("the browser that opens pages doesn't let other apps see its tabs")
            end()
            guard case .tabs(let tabs) = lookup else {
                guard case .blocked(let why) = lookup, !isAlone else { return try await openOne("Couldn't check for an open \(site) tab · opened one") }
                guard mayAsk else { throw ToolError.failed("the open tabs couldn't be checked") }
                guard await session.confirm("open a new \(site) tab, as I couldn't check whether one is open: \(why)", seconds: PhoneLink.confirmSeconds, takesYes: true) else {
                    throw ToolError.failed("Not opened: the open tabs couldn't be checked, and the user didn't want a new one. Leave it at that.")
                }
                session.phase = .acting("Opening page")
                return try await openOne("Couldn't check for an open \(site) tab · opened one")
            }
            var tab: Tab, goesThere = false
            switch plan(for: url, among: tabs, namesSite: isNamed, prefersInbox: prefersInbox) {
            case .open: return try await openOne("No \(site) tab found · opened one")
            case .reuse(let found, let elsewhere): (tab, goesThere) = (found, elsewhere)
            case .ask(let several):
                if isAlone { return try await openOne("Several \(site) tabs are open · opened one more") }
                guard mayAsk else { throw ToolError.failed("several \(site) tabs are open, in different windows") }
                let shown = Array(several.prefix(4)), answer = await session.ask(question(shown, site))
                session.phase = .acting("Opening page")
                if choose(answer) == .new { return try await openOne("Opened a new \(site) tab") }
                guard let chosen = pick(answer, from: shown) else { throw ToolError.failed("Not opened: several \(site) tabs are open, and it isn't clear which one the user wants. They said: \(answer)") }
                tab = chosen
                if case .reuse(_, let elsewhere) = plan(for: url, among: [chosen], namesSite: true, prefersInbox: prefersInbox) { goesThere = elsewhere }
            }
            if browser.map({ isStill(tab, in: hands.look($0)) }) == true, let browser, (try? hands.show(browser, tab)) != nil, await isThere(host: url.host(), browser, hands) {
                if goesThere { try hands.go(browser, url); await hands.pause() }
                let told = "Reused an existing \(site) tab"
                session.showPreference(Interface.text(told, with: site))
                return told
            }
            if attempt == 1 { break }   // a tab was moved or closed meanwhile, so it looks once more
        }
        return try await openOne("Couldn't switch to the \(site) tab · opened one")
    }

    /// Tabs are only known by their place, so it has to be the same page there still.
    private static func isStill(_ tab: Tab, in lookup: Lookup) -> Bool {
        guard case .tabs(let now) = lookup else { return false }
        return now.contains { $0.window == tab.window && $0.index == tab.index && URL(string: $0.url)?.host() == URL(string: tab.url)?.host() }
    }
    private static func isThere(host: String?, _ browser: Browser, _ hands: Hands) async -> Bool {
        for _ in 0..<8 {
            if let front = hands.front(browser).flatMap(URL.init(string:))?.host(), let host, RuleKey.bare(front) == RuleKey.bare(host) { return true }
            await hands.pause()
        }
        return false
    }

    nonisolated static func name(of url: URL) -> String {
        guard let host = url.host() else { return "matching" }
        let names = RuleKey.known.keys.filter { RuleKey.isSite(host, $0) }.sorted { $0.count > $1.count }
        return names.first.map { ["youtube": "YouTube", "github": "GitHub", "chatgpt": "ChatGPT", "tiktok": "TikTok", "whatsapp": "WhatsApp", "linkedin": "LinkedIn", "deepseek": "DeepSeek"][$0] ?? $0.capitalized } ?? RuleKey.bare(host)
    }

    // MARK: Asking which

    nonisolated static func question(_ tabs: [Tab], _ site: String) -> String {
        "\(tabs.count) \(site) tabs are open, in different windows. Which one? " + tabs.enumerated().map { "\($0 + 1): \($1.title.isEmpty ? "without a title" : String($1.title.prefix(40)))" }.joined(separator: ", ") + ". Or a new one?"
    }
    nonisolated static func choose(_ answer: String) -> Wish? {
        if RuleKey.has(#"\bnew\b|\bneither\b|\bnone\b|新"#, answer) { return .new }
        return RuleKey.has(#"\bopen (?:one|tab)\b|\bexisting\b|\balready\b|\bthat['’]?s open\b|\bone (?:that is|that's) open\b|已"#, answer) ? .reuse : nil
    }
    nonisolated static func pick(_ answer: String, from tabs: [Tab]) -> Tab? {
        let lower = answer.lowercased()
        let numbers = [["1", "one", "first", "一", "第一"], ["2", "two", "second", "二", "第二"], ["3", "three", "third", "三", "第三"], ["4", "four", "fourth", "四", "第四"]]
        // "The second one": the "one" there isn't a number.
        let words = lower.replacingOccurrences(of: #"\b(first|second|third|fourth|last|that|this)\s+one\b"#, with: "$1", options: .regularExpression).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if words.contains("last") { return tabs.last }
        let named = numbers.indices.filter { n in numbers[n].contains { words.contains($0) || $0.count > 1 && !$0.first!.isASCII && lower.contains($0) } }
        if named.count == 1, tabs.indices.contains(named[0]) { return tabs[named[0]] }
        let titled = tabs.filter { !$0.title.isEmpty && lower.count > 2 && ($0.title.lowercased().contains(lower) || lower.contains($0.title.lowercased())) }
        return titled.count == 1 ? titled[0] : nil
    }

    // MARK: The real browser

    static let real = Hands(
        usual: { NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!).flatMap(Bundle.init(url:))?.bundleIdentifier.flatMap(Browser.init(rawValue:)) },
        look: { browser in
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: browser.rawValue).isEmpty else { return .tabs([]) }
            // A browser that hangs must not make the user wait for the two minutes AppleScript would.
            do { return lookup(try BrowserControl.run("with timeout of 3 seconds\n\(BrowserScript.quickTabs(browser))\nend timeout", browser: browser), of: browser) } catch {
                let why = (error as? ToolError)?.message ?? error.localizedDescription
                return .blocked(why.contains("Two copies") ? "two copies of \(browser.name) are running" : why.contains("blocked") ? "macOS doesn't let \(AppName.current) control \(browser.name). You can allow it in System Settings, Privacy and Security, Automation" : "\(browser.name) didn't answer")
            }
        },
        show: { try BrowserControl.run(BrowserScript.switchTab($0, window: $1.window, tab: $1.index), browser: $0) },
        go: { try BrowserControl.run(BrowserScript.navigate($0, url: $1.absoluteString, newTab: false), browser: $0) },
        open: { url, browser in
            if let browser { try BrowserControl.run(BrowserScript.navigate(browser, url: url.absoluteString, newTab: true), browser: browser) } else { try await AppControl.open(url.absoluteString) }
        },
        front: { try? BrowserControl.run(BrowserScript.address($0), browser: $0) },
        pause: { try? await Task.sleep(for: .milliseconds(120)) })
}
