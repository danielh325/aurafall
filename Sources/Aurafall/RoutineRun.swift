import AppKit

/// What was really done for a request, step by step and over all of the AI's goes, in a form that can be done again without a picture of the screen.
@MainActor
enum RoutineTrace {
    private(set) static var steps: [[String: Any]] = []
    /// Something in it can't be repeated blindly.
    private(set) static var isSpoiled = true
    private static var inner: [[String: Any]]?

    static func begin() { (steps, isSpoiled, inner, before) = ([], false, nil, front()) }
    static func spoil() { isSpoiled = true }
    /// The app that was in front already. Tests have their own.
    private static var before: String?
    static var front: () -> String? = { NSWorkspace.shared.frontmostApplication.flatMap { PasswordApps.matches($0.bundleIdentifier) ? nil : $0.localizedName } }

    /// The steps, if they are all of what was done. If the request names an app that was there already, opening it belongs to them: next time it may not be.
    static func whole(for request: String) -> [[String: Any]]? {
        guard !isSpoiled, let first = steps.first else { return nil }
        guard !Routine.openers.contains(first["tool"] as? String ?? ""), let before, SpokenWords(raw: request).only(SpokenWords(raw: before).plain) != nil else { return steps }
        return [["tool": "open_app", "args": ["name": before]]] + steps
    }

    /// Everything that was typed comes from the request itself, word for word, so the AI made up none of it.
    static func isAllSaid(in request: String, with more: [[String: Any]]) -> Bool {
        let said = SpokenWords(raw: request), typed = (steps + more).filter { $0["tool"] as? String == "type_text" }.compactMap { ($0["args"] as? [String: Any])?["text"] as? String }
        return !typed.isEmpty && typed.allSatisfy { text in
            let words = SpokenWords(raw: text).plain
            return !words.isEmpty && words.count <= said.plain.count && (0...said.plain.count - words.count).contains { Array(said.plain[$0..<$0 + words.count]) == words }
        }
    }

    private static let looks: Set<String> = ["screenshot", "ui_tree", "list_windows", "list_apps", "browser_tabs", "set_status", "annotate", "remember"]
    private static let holders: Set<String> = ["do_steps", ReactionLog.toolName, TeachByVoice.toolName]

    /// Before a step: what it is by name, as a place on the screen or a number in a list is another one next time.
    static func named(_ tool: String, _ args: [String: Any]) -> (tool: String, args: [String: Any])? {
        switch tool {
        case "click", "ui_press":
            guard args["button"] as? String != "right", Tools.int(args["clicks"]) ?? 1 == 1, let name = nameOf(tool, args) else { return nil }
            return (PressWhenShown.toolName, ["name": name])
        default: return (tool, args)
        }
    }
    static func did(_ tool: String, _ named: (tool: String, args: [String: Any])?, isError: Bool) {
        if looks.contains(tool) || holders.contains(tool) || isSpoiled { return }
        guard !isError, let named else { return spoil() }
        let step: [String: Any] = ["tool": named.tool, "args": named.args]
        if inner != nil { inner?.append(step) } else { steps.append(step) }
    }
    /// What waits for a yes stays together with it.
    static func beginConfirmed() { inner = [] }
    static func endConfirmed(_ args: [String: Any], isError: Bool) {
        guard let done = inner else { return }
        inner = nil
        guard !isError, !done.isEmpty else { return spoil() }
        steps.append(["tool": Routine.confirming, "args": ["description": args["description"] as? String ?? "", "kind": args["kind"] as? String ?? "", "steps": done]])
    }

    /// The name of what is at that place or number, if nothing else in the window is called that. Tests have their own.
    static var nameOf: (_ tool: String, _ args: [String: Any]) -> String? = { tool, args in
        guard Tools.standIn == nil, let seen = AXTree.seen, !seen.isLate else { return nil }
        let things = seen.all.map { PressWhenShown.Thing(info: $0.info, id: $0.element) }
        let point = tool == "ui_press" ? Tools.int(args["index"]).flatMap(AXTree.center) : Tools.double(args["x"]).flatMap { x in Tools.double(args["y"]).flatMap { ScreenCapture.shared.pointNow(x: x, y: $0) } }
        return point.flatMap { name(at: $0, in: things) }
    }
    static func name(at point: CGPoint, in things: [PressWhenShown.Thing]) -> String? {
        let hit = things.filter { $0.info.actionable && $0.info.enabled && !$0.info.name.isEmpty && $0.info.frame?.contains(point) == true }.min { area($0) < area($1) }
        guard let hit else { return nil }
        let name = hit.info.name.components(separatedBy: " — ")[0]
        // A long one is what a row says today, and one that sends is only pressed after a yes.
        guard name.count <= 60, let found = PressWhenShown.match([PressWhenShown.plain(name)], in: things).first, PressWhenShown.match([PressWhenShown.plain(name)], in: things).count == 1, found.key == hit.key else { return nil }
        return name
    }
    private static func area(_ thing: PressWhenShown.Thing) -> CGFloat { thing.info.frame.map { $0.width * $0.height } ?? .infinity }
}

/// Whether the chat that is open is the right one, looked at by the app itself just before a message goes out.
@MainActor
enum RoutineCheck {
    struct View { var things: [PressWhenShown.Thing], window: CGRect, field: CGRect? }

    /// Its name has to be at the top of the part of the window the message is typed in. In a list beside that, or in a message, it says nothing.
    static func isHeading(_ name: String, in view: View) -> Bool {
        let wanted = SpokenWords(raw: name).plain
        guard !wanted.isEmpty, let field = view.field, field.width > 40, field.minY > view.window.minY + view.window.height * 0.4 else { return false }
        let part = CGRect(x: field.minX - 60, y: view.window.minY, width: field.width + 120, height: max(130, view.window.height * 0.2))
        return view.things.contains { thing in
            guard let frame = thing.info.frame, part.contains(frame.center), frame.maxY < field.minY, !["AXTab", "AXTextField", "AXTextArea", "AXComboBox", "AXRadioButton"].contains(thing.info.role) else { return false }
            let shown = SpokenWords(raw: thing.info.name.isEmpty || thing.info.name == thing.info.value ? thing.info.value : "\(thing.info.name) \(thing.info.value)")
            return shown.only(wanted) != nil && shown.plain.count <= wanted.count * 2 + 4
        }
    }

    /// Whom the steps before a message look for: what they type or press that the user had said, other than the message.
    static func names(in steps: [[String: Any]], sending inner: [[String: Any]], for request: String) -> [String] {
        let said = SpokenWords(request)
        var texts = steps.compactMap { step -> (tool: String, text: String)? in
            let args = step["args"] as? [String: Any] ?? [:]
            guard let tool = step["tool"] as? String, let text = (tool == "type_text" ? args["text"] : tool == PressWhenShown.toolName ? args["name"] : nil) as? String else { return nil }
            return (tool, text)
        }
        if !inner.contains(where: { $0["tool"] as? String == "type_text" }), let message = texts.lastIndex(where: { $0.tool == "type_text" }) { texts.remove(at: message) }
        var found: [String] = []
        for (_, text) in texts {
            let words = SpokenWords(raw: text).plain, isKnown = found.contains { SpokenWords(raw: $0).plain == words }
            if !isKnown, said.plain.count >= words.count, !words.isEmpty, (0...said.plain.count - words.count).contains(where: { Array(said.plain[$0..<$0 + words.count]) == words }) { found.append(text) }
        }
        return found
    }
    /// The address of one conversation, "…/direct/t/123", is as good as its name.
    static func opensOneChat(_ steps: [[String: Any]]) -> Bool {
        steps.contains { step in
            guard let url = (step["args"] as? [String: Any])?["url"] as? String, let path = URL(string: url)?.pathComponents.filter({ $0 != "/" }) else { return false }
            return path.count >= 2 && path.last!.contains(where: \.isNumber)
        }
    }

    /// What is in the way of sending; nil if nothing is.
    static func problem(before step: [String: Any], after steps: [[String: Any]], for request: String) async -> String? {
        let inner = (step["args"] as? [String: Any])?["steps"] as? [[String: Any]] ?? [], names = names(in: steps, sending: inner, for: request)
        if names.isEmpty { return opensOneChat(steps) ? nil : "it isn't clear which chat this is for" }
        guard let view = await look() else { return "the window couldn't be read" }
        for name in names where !isHeading(name, in: view) { return "“\(name)” isn't the heading of the open chat" }
        return nil
    }

    /// Tests have a pretend window.
    static var look: () async -> View? = {
        guard let app = NSWorkspace.shared.frontmostApplication, !PasswordApps.matches(app.bundleIdentifier) else { return nil }
        let element = AX.app(app.processIdentifier, timeout: 0.3), window = PressWhenShown.Window.front()
        guard let frame = AX.element(element, kAXFocusedWindowAttribute).flatMap(AX.frame) else { return nil }
        let field = AX.element(element, kAXFocusedUIElementAttribute).flatMap(AX.frame)
        let list = (try? await window.list()) ?? [], words = (try? await window.words()) ?? []
        return View(things: list + words, window: frame, field: field)
    }
}

/// Does the steps of a routine. Those that send go through the same question as ever, after a look at whether it is the right chat.
@MainActor
final class RoutineRun {
    private(set) var log: [String] = [], failed = false, interrupted = false, declined = false
    var hasBegun: Bool { !log.isEmpty }

    func run(_ steps: [[String: Any]], for request: String) async {
        var waiting: [[String: Any]] = []
        func go() async -> Bool {
            guard !waiting.isEmpty else { return true }
            let run = StepRun()
            run.add(waiting)
            await run.finish()
            waiting = []
            log += run.log
            (failed, interrupted) = (run.failed || run.isDoubtful, run.interrupted)
            return !failed && !interrupted
        }
        for (i, step) in steps.enumerated() {
            if waiting.count == Tools.maxSteps { guard await go() else { return } }
            guard step["tool"] as? String == Routine.confirming else { waiting.append(step); continue }
            guard await go() else { return }
            if let problem = await RoutineCheck.problem(before: step, after: Array(steps[..<i]), for: request) {
                log.append("Not sent: \(problem). Nothing was asked yet.")
                failed = true
                return
            }
            var args = step["args"] as? [String: Any] ?? [:]
            args["look"] = false
            let result = await Tools.call(Routine.confirming, args)
            log.append("\(Routine.confirming): \(result.text)")
            interrupted = result.interrupted
            // They said no, so there is nothing for the AI to put right.
            declined = result.text.hasPrefix("cancelled")
            failed = result.isError
            if interrupted || declined || failed { return }
        }
        _ = await go()
    }
}
