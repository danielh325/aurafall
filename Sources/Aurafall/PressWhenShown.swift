import AppKit

/// Presses something by its name the moment it shows up, so Claude needn't look at the screen in between.
@MainActor
enum PressWhenShown {
    static let toolName = "press_when_shown"

    /// Something in a window that has a name.
    struct Thing {
        let info: UIElementInfo
        /// The same at the next look if it is still the same thing.
        let id: AnyHashable
        var element: AXUIElement?
        /// Words in the window's picture instead of something the app has listed.
        var isRead = false
        /// A page often puts the next "Next" in the place of the last one, so what it says counts too.
        var key: [AnyHashable] { [id, label] }
        var label: String { info.actionable ? info.name : "\(info.name) \(info.value)" }
        /// To tell pages apart: without numbers, as a clock that goes on makes no new page, and without letters that can be read in two ways.
        @MainActor var text: String { label.lowercased().filter { $0.isLetter && !(isRead && unsure.contains($0)) } }
    }

    /// Where to look and how to press. Tests have a pretend one.
    struct Window {
        /// The app's own list, nil if there was no time for all of it: half a list hides a second button, or the question a button answers.
        var list: @MainActor () async throws -> [Thing]?
        /// The words in its picture, nil without one. Reading them takes longer, so that is for windows that don't give out a list.
        var words: @MainActor () async throws -> [Thing]? = { [] }
        /// When Claude last looked.
        var seen: @MainActor () async -> Sight = { Sight() }
        var press: @MainActor (Thing) async throws -> Void
    }

    /// What was in the window at one moment; nil where that isn't known.
    struct Sight {
        var list: [Thing]?, words: [Thing]?
        subscript(thing: Thing) -> [Thing]? { thing.isRead ? words : list }

        /// Whether it could be pressed then; nil if that isn't known. `names` are the wanted ones it goes by.
        @MainActor func had(_ thing: Thing, as names: [String]) -> Bool? {
            func isIt(_ other: Thing) -> Bool { names.contains { isCalled($0, other) } }
            guard let then = self[thing] else {
                // Known only the other way round, which can tell that it was there, but not that it wasn't.
                return (thing.isRead ? list : words)?.contains(where: isIt) == true ? true : nil
            }
            // The light reader can make something else of the same words the next time.
            return then.contains { $0.info.enabled && (thing.isRead ? isIt($0) : $0.key == thing.key || $0.label == thing.label && isNear($0.info.frame, thing.info.frame)) }
        }
    }

    /// The last thing done since Claude looked, or since something was pressed here, which is when `sight` is known.
    struct Act {
        var isOnly = true, point: CGPoint?, next = Next.maybe, sight: Sight?
    }
    /// What it leads to: at most a part that follows (a choice, or something typed), maybe a new page, surely one, or a window that may still show its old one.
    enum Next { case same, maybe, page, window }
    static var last: Act?
    /// The words in the front window when Claude last looked, if it doesn't give out a list.
    static var seenWords: Task<[Thing]?, Never>?
    /// The app things are pressed in: the one Claude saw in front, or the one a step has brought there since. Another one can come to the front by itself.
    static var app: pid_t?

    /// Claude only gets to see what a look between two steps has found once all of them are done.
    static func looked() { if !Tools.batching { (last, app) = (nil, inFront) } }

    /// Before each other step.
    static func did(_ tool: String, _ args: [String: Any] = [:]) {
        let keys = (args["keys"] as? String ?? "").lowercased(), text = args["text"] as? String ?? ""
        let submits = tool == "type_text" && text.contains("\n") || keys.hasSuffix("return") || keys.hasSuffix("enter")
        if last != nil, !submits, ["type_text", "ui_set_value", "scroll", "move_mouse"].contains(tool) || editing.contains(keys) {
            // None of these brings up a new page, so what was done before still counts.
            if tool == "scroll" { last?.isOnly = false }
        } else {
            last = Act(isOnly: last == nil, next: opening.contains(tool) ? .window : submits ? .page : .maybe, sight: last?.sight)
        }
    }
    /// And after it.
    static func finished(_ tool: String) { if opening.contains(tool) { app = inFront } }

    private static var inFront: pid_t? { try? AppControl.find(nil).processIdentifier }
    private static let editing: Set<String> = ["tab", "shift+tab", "up", "down", "delete", "backspace", "cmd+a", "cmd+c", "cmd+x", "cmd+v", "cmd+z"]
    private static let opening: Set<String> = ["open_app", "open_url", "activate_app", "window_action", "click_dock_item", "spotlight", "switch_space",
                                               "browser_navigate", "browser_switch_tab", "browser_back", "browser_forward", "browser_reload"]

    private static let usualWait: TimeInterval = 10, longestWait: TimeInterval = 120
    /// A window with fewer things than this says nothing about itself. The others are only read from their picture now and then.
    static let fewThings = 8
    private static let betweenPictures: TimeInterval = 0.5
    /// A new page has settled after the first. After the second, nothing has come.
    private static let settled: TimeInterval = 0.35, unchanged: TimeInterval = 1
    /// When nothing more happens, the name was probably wrong. Until something does, it may just take long.
    private static let patience: TimeInterval = 2, longestPatience: TimeInterval = 5

    /// Returns how long it took.
    static func run(_ wanted: String, seconds: Double?, in window: Window) async throws -> TimeInterval {
        let names = wanted.split(separator: "|").map { plain(String($0)) }.filter { !$0.isEmpty }
        guard !names.isEmpty else { throw ToolError.invalid("Missing 'name'") }
        if !Tools.isApproved, names.contains(where: isRisky) { throw ToolError.failed(needsApproval(wanted)) }
        let control = ComputerControl.shared, generation = control.generation
        let start = Date(), limit = min(longestWait, max(1, seconds ?? usualWait))
        let before = last, seen = await window.seen()
        var first = Sight(), words: [Thing] = [], read = start, waits = min(longestPatience, max(patience, limit / 5))
        var keys: Set<[AnyHashable]>?, texts: Set<String> = [], moved = start, changed = start, came = start, candidate: Thing?, isWaiting = false
        while true {
            try control.check(generation)   // Stop, or the user's hand on the mouse
            let began = Date(), list = try await window.list(), busy = Date().timeIntervalSince(began)
            if keys == nil { first.list = list }
            var found = match(names, in: list ?? [])
            if found.isEmpty {
                if (list ?? []).count < fewThings || candidate != nil || began.timeIntervalSince(read) > betweenPictures {
                    let picture = try await window.words()
                    (words, read, first.words) = (picture ?? [], Date(), first.words ?? picture)
                }
                found = match(names, in: words)
            }
            let all = (list ?? []) + words, nowKeys = Set(all.map(\.key)), nowTexts = Set(all.map { $0.text })
            if nowKeys != keys {
                if keys != nil { waits = patience }
                (keys, moved) = (nowKeys, Date())
            }
            if nowTexts != texts { (texts, changed) = (nowTexts, Date()) }
            let quiet = Date().timeIntervalSince(changed), thing = found.count == 1 ? found[0] : nil
            let isSame = thing.map { ($0.isRead || $0.label == candidate?.label) && isNear($0.info.frame, candidate?.info.frame) } ?? false
            if !isSame { came = Date() }
            var verdict = Verdict.wait
            // The button often comes a moment after a heading with the same words.
            if let thing, let frame = thing.info.frame, thing.info.enabled, thing.info.actionable || thing.isRead || quiet > settled {
                let sight = Sight(list: list, words: thing.isRead ? words : nil)
                verdict = judge(thing, as: names.filter { isCalled($0, thing) }, after: before, seen: seen, first: first, now: sight, quiet: quiet, stood: Date().timeIntervalSince(came))
                if verdict == .press, isSame {
                    if !Tools.isApproved, isRisky(plain(thing.info.name)) || names.contains(where: { vague.contains($0) && isCalled($0, thing) }) && isGrave(around: frame, all) {
                        throw ToolError.failed(needsApproval(wanted))
                    }
                    try control.check(generation)
                    Session.shared.phase = .acting("Clicking")
                    try await window.press(thing)
                    last = Act(point: frame.center, next: next(after: thing, before: before), sight: sight)
                    return Date().timeIntervalSince(start)
                }
            }
            candidate = thing
            let elapsed = Date().timeIntervalSince(start), still = Date().timeIntervalSince(moved)
            let isComing = thing?.info.enabled == false && limit > usualWait || still > waits && isWorking(all)
            if elapsed > limit || (found.count > 1 ? quiet > settled : verdict == .look || still > waits && !isComing) {
                let why = found.count > 1 ? "is there \(found.count) times" : thing == nil ? "hasn't come up" : thing?.info.enabled == false ? "is greyed out" : "is still the one from before"
                throw ToolError.failed("\"\(wanted)\" \(why) after \(String(format: "%.1f", elapsed)) s, so look at the screenshot.")
            }
            if !isWaiting, elapsed > betweenPictures {
                isWaiting = true
                Session.shared.phase = .acting("Waiting for \(wanted.split(separator: "|")[0].prefix(24))")
            }
            // Asking for a long list holds up both apps, so most of the time has to be theirs.
            try await Task.sleep(for: .seconds(verdict == .press ? 0.04 : began.timeIntervalSinceNow > -0.025 ? 0.06 : max(0.15, busy * 3)))
        }
    }

    private enum Verdict { case press, wait, look }

    /// The same button again, or a page's old one while the new page is on its way, mustn't be pressed by mistake. When in doubt, Claude looks.
    private static func judge(_ thing: Thing, as names: [String], after act: Act?, seen: Sight, first: Sight, now: Sight, quiet: TimeInterval, stood: TimeInterval) -> Verdict {
        guard let act else { return .press }   // nothing was done since Claude looked, so nothing is on its way
        let earlier = act.sight ?? seen, wasThere = earlier.had(thing, as: names)
        if !(wasThere ?? first.had(thing, as: names) ?? true) { return act.next != .window || stood > settled ? .press : .wait }
        if let then = (act.isOnly ? earlier[thing] : nil) ?? first[thing], let now = now[thing], isNewPage(then, now) { return quiet > settled ? .press : .wait }
        switch act.next {
        case .same: return quiet > unchanged ? .press : .wait
        case .page, .window: return .wait
        case .maybe:
            // Claude has seen it and would have pressed it itself, or it was just pressed. So the next one is meant, however long that takes.
            let isNext = act.sight == nil && wasThere == true || act.point.flatMap { thing.info.frame?.contains($0) } == true
            return isNext || quiet < unchanged ? .wait : .look
        }
    }

    /// Most pages have more than one text of their own. A status line is only one, and a page that is still empty has none.
    private static func isNewPage(_ then: [Thing], _ now: [Thing]) -> Bool {
        let before = Set(then.map { $0.text }), after = Set(now.map { $0.text })
        return before.subtracting(after).count > 1 && after.subtracting(before).count > 1
    }

    private static func next(after thing: Thing, before act: Act?) -> Next {
        let role = thing.info.role
        // A search changes what is there, and so does a menu, unless it is one to choose a value from.
        if staying.contains(role) { return thing.info.name.range(of: searching, options: [.regularExpression, .caseInsensitive]) == nil ? .same : .maybe }
        return role == "AXLink" ? .page : role == "AXMenuItem" && act?.next == .same ? .same : .maybe
    }
    private static let staying: Set<String> = ["AXRadioButton", "AXCheckBox", "AXSwitch", "AXPopUpButton", "AXTextField", "AXTextArea", "AXComboBox"]
    private static let searching = "search|filter|find|搜索|查找|筛选|검색|찾기|필터"

    /// Then it is worth waiting for even if nothing moves.
    static func isWorking(_ things: [Thing]) -> Bool {
        things.contains { !$0.info.actionable && "\($0.info.name) \($0.info.value)".range(of: working, options: [.regularExpression, .caseInsensitive]) != nil }
    }
    private static let working = #"\p{L}{2}ing\b[^.…]{0,40}(?:…|\.\.\.)|please wait|중(?:…|\.\.\.)|正在|请稍"#

    // MARK: Names

    /// How a name is compared: without capitals, extra spaces, dots and arrows.
    static func plain(_ s: String) -> String {
        let words = s.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "...", with: "…").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let core = words.trimmingCharacters(in: ornaments)
        return core.isEmpty ? words : core
    }
    private static let ornaments = CharacterSet(charactersIn: " …:→←›‹»«↓↑↗▾▼▸✓•*")

    /// Everything called by the first of these names that is there: what is open on top before what is behind it, and controls before mere words.
    static func match(_ names: [String], in things: [Thing]) -> [Thing] {
        // Nothing behind a sheet can be pressed.
        let reachable = things.contains { $0.info.layer == "sheet" } ? things.filter { $0.info.layer != nil } : things
        for name in names {
            let called = reachable.filter { isCalled(name, $0) }
            guard let best = called.map({ UIElementOrdering.group($0.info) }).min() else { continue }
            let alike = called.filter { UIElementOrdering.group($0.info) == best }.map { ($0, $0.info.frame ?? .null) }
            // A link in a button, or a cell in a row, is one thing: the inner one.
            return alike.enumerated().filter { i, outer in
                !alike.enumerated().contains { j, inner in i != j && outer.1.contains(inner.1) && (outer.1 != inner.1 || i < j) }
            }.map(\.element.0)
        }
        return []
    }

    /// A control's title, description and placeholder are joined in its name; the text of mere words is their value.
    static func names(of thing: Thing) -> [String] {
        let i = thing.info
        return ([i.name] + i.name.components(separatedBy: " — ") + (i.actionable ? [] : [i.value])).map(plain).filter { !$0.isEmpty }
    }
    private static func isCalled(_ name: String, _ thing: Thing) -> Bool {
        names(of: thing).contains { thing.isRead ? isAlike($0, name) : $0 == name }
    }

    /// The light reader takes "Install" for "In8tall". Only signs that don't belong in a word may stand for a letter: "Stop" isn't "Step".
    static func isAlike(_ read: String, _ name: String) -> Bool {
        read.count == name.count && zip(read, name).allSatisfy { $0 == $1 || lookalikes[$0]?.contains($1) == true }
    }
    private static let lookalikes: [Character: [Character]] = ["8": ["e", "s"], "0": ["o", "e"], "1": ["l", "i"], "9": ["g", "a"], "@": ["e", "a"], "5": ["s"], "$": ["s"], "•": ["e"],
                                                               "l": ["i"], "i": ["l"], "|": ["l", "i"], "!": ["l", "i"]]
    private static let unsure = Set(lookalikes.values.joined())

    private static func isNear(_ a: CGRect?, _ b: CGRect?) -> Bool {
        guard let a, let b else { return false }
        return abs(a.midX - b.midX) <= 2 && abs(a.midY - b.midY) <= 2
    }

    // MARK: What it doesn't press unseen

    /// The instructions already tell Claude to ask first. This is a second net, since here it presses something it hasn't seen.
    static func isRisky(_ name: String) -> Bool { name.range(of: risky, options: .regularExpression) != nil }
    private static let risky = #"\b(?:send|post|(?:un)?publish|share|submit|reply|comment|invite|call|pay|buy|purchase|order|check ?out|(?:un)?subscribe|donate|transfer|withdraw|upgrade|renew|delete|remove|erase|destroy|wipe|trash|bin|empty|discard|clear|reset|restore|revert|roll ?back|don't save|replace|overwrite|(?:un)?install|revoke|terminate|quit|leave|block|restart|shut ?down|log ?out|sign(?! ?in\b)|book|reserve|bid|bet|sell|trade|go live|start (?:\w+ )*trial|confirm(?= \w)|close (?:\w+ )?account|accept|agree|allow|authori[sz]e|grant|approve|trust|enable|disable|(?:de)?activate|turn off|cancel(?= \w)|merge|push|deploy)\b|\bformat (?:(?:this|the|your) )?(?:disk|drive|volume|card)|发送|发布|发表|提交|分享|评论|回复|邀请|支付|付款|购买|下单|订购|订阅|退订|转账|删除|移除|清空|清除|抹掉|废纸篓|丢弃|不保存|替换|覆盖|重置|恢复|还原|卸载|安装|退出|登出|注销|停用|禁用|允许|同意|接受|授权|批准|信任|合并|部署|보내기|전송|게시|공유|제출|초대|결제|구매|주문|구독|송금|삭제|제거|지우기|비우기|휴지통|저장 안|대치|덮어쓰기|초기화|복원|설치|종료|로그아웃|탈퇴|비활성화|허용|동의|수락|승인"#

    /// What "OK" does depends on the question it answers.
    static let vague: Set<String> = ["ok", "okay", "yes", "continue", "confirm", "proceed", "next", "done", "apply", "go", "start", "finish", "got it", "i understand", "format",
                                             "好", "好的", "是", "确定", "确认", "继续", "下一步", "完成", "格式化", "확인", "예", "네", "계속", "다음", "완료", "포맷"]

    static func isGrave(around frame: CGRect, _ things: [Thing]) -> Bool {
        things.filter { ($0.info.frame ?? .null).intersects(frame.insetBy(dx: -300, dy: -200)) }.contains { thing in
            let text = "\(thing.info.name) \(thing.info.value)".lowercased()
            let readings = thing.isRead ? [\[Character].first, \.last].map { way in String(text.map { lookalikes[$0]?[keyPath: way] ?? $0 }) } : []
            return ([text] + readings).contains { $0.range(of: grave, options: .regularExpression) != nil }
        }
    }
    private static let grave = #"\b(?:delet|eras|remov|discard|destroy|wip(?:e|ing)|trash|reset|restor|revert|permanent|irrevers|overwrit|replac|purchas|pay|charge|(?:un)?subscri|renew|donat|transfer|withdraw|send|(?:un)?publish|post(?!al|code)|submit|invit|password|passcode|allow|permission|(?:un)?install|agree|authori[sz]|revok|disabl|deactivat|terminat|unsaved|restart|merg|deploy)|\b(?:order|access|bin|accept|trust|los[et]|quit|undone|forever|are you sure|without saving|turn(?:ing)? off|shut(?:ting)? ?down|(?:log|sign)(?:g?ing)? ?out)\b|\bformat(?:ting)? (?:(?:this|the|your) )?(?:disk|drive|volume|card)|(?:^ ?|\bto )format\b[^?]*\?|[$€£¥₩] ?\d|删除|移除|清空|废纸篓|重置|恢复|支付|付款|购买|订阅|发送|发布|提交|密码|允许|权限|安装|卸载|格式化|同意|注销|停用|确定要|삭제|제거|휴지통|초기화|포맷|복원|결제|구매|구독|보내|게시|제출|암호|비밀번호|허용|권한|설치|동의|탈퇴|비활성화|정말"#

    private static func needsApproval(_ wanted: String) -> String {
        "Not pressed: \"\(wanted)\" may send, pay, delete, publish or allow something here. Read what it says; if that is what the user wants, put it in the steps of confirm_action."
    }
}

extension PressWhenShown.Window {
    /// The window in front. Only of apps with a Dock icon, so never macOS's own questions about access and passwords.
    @MainActor static func front(of app: @escaping @MainActor () -> NSRunningApplication? = { inFront }) -> Self {
        var picture: (data: CFData, area: CGRect)?, words: [PressWhenShown.Thing] = [], pause = Date.distantPast
        func current() throws -> NSRunningApplication? {
            guard let app = app() else { return nil }
            PressWhenShown.app = PressWhenShown.app ?? app.processIdentifier
            guard PressWhenShown.app == app.processIdentifier else { throw ToolError.failed("Another app came to the front. Take a look.") }
            return app
        }
        return Self(list: {
            guard let app = try current() else { return [] }
            guard Date() > pause else { return nil }
            let found = try things(in: app)
            // Asking all the time would hold up both apps. Until then the picture shows all that can be pressed.
            if found == nil { pause = Date() + 1 }
            return found
        }, words: {
            guard let app = try current(), let shot = try await ScreenCapture.shared.frontWindow(of: app) else { return nil }
            let image = shot.image, area = shot.area, data = image.dataProvider?.data
            if let data, let picture, picture.area == area, CFEqual(data, picture.data) { return words }
            picture = data.map { ($0, area) }
            let id = app.processIdentifier, enlarged = CGFloat(image.width) < area.width * 1.5 ? 3.0 : 1.0
            words = await Task.detached(priority: .userInitiated) { ScreenText.read(image, enlarged: enlarged) }.value.map {
                let frame = CGRect(x: area.minX + $0.frame.minX * area.width, y: area.minY + $0.frame.minY * area.height,
                                   width: $0.frame.width * area.width, height: $0.frame.height * area.height)
                return PressWhenShown.Thing(info: UIElementInfo(role: "AXStaticText", name: "", value: $0.text, frame: frame, enabled: true), id: id, isRead: true)
            }
            return words
        }, seen: {
            let seen = AXTree.seen, list = seen?.isLate == false ? seen?.all.map { PressWhenShown.Thing(info: $0.info, id: $0.element) } : nil
            return PressWhenShown.Sight(list: list, words: await PressWhenShown.seenWords?.value ?? nil)
        }, press: { try await press($0, in: current()) })
    }

    /// All that the app says is in its window, or nil if that takes too long.
    @MainActor static func things(in app: NSRunningApplication) throws -> [PressWhenShown.Thing]? {
        let found = try AXTree.find(app: app, maxNodes: 0, until: Date() + 0.15)
        return found.isLate ? nil : found.all.map { PressWhenShown.Thing(info: $0.info, id: $0.element, element: $0.element) }
    }

    @MainActor static func press(_ thing: PressWhenShown.Thing, in app: NSRunningApplication?) async throws {
        var point = thing.info.frame?.center
        if let element = thing.element {
            guard AX.visibleFrame(element, in: AX.surroundings(of: element)) != nil else { throw ToolError.failed("It is there but out of view. Scroll to it first.") }
            point = try await AXTree.press(thing.info, element)
        }
        guard let point else { return }   // pressed without the mouse
        guard let app, AppControl.owner(at: point) == app.processIdentifier else { throw ToolError.failed("Another window is in front of it. Take a look.") }
        try await ComputerControl.shared.click(at: point)
    }

    @MainActor static var inFront: NSRunningApplication? {
        NSWorkspace.shared.frontmostApplication.flatMap { $0.activationPolicy == .regular && $0.processIdentifier != getpid() ? $0 : nil }
    }
}
