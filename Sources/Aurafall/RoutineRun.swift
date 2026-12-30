import AppKit

/// What was really done for a request, step by step and over all of the AI's goes, in a form that can be done again without a picture of the screen.
@MainActor
enum RoutineTrace {
    private(set) static var steps: [[String: Any]] = []
    /// Something in it can't be repeated blindly.
    private(set) static var isSpoiled = true

    static func begin() { (steps, isSpoiled, before) = ([], false, front()) }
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
        steps.append(step)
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

/// Does the steps of a routine, some at a time as only so many fit in one go.
@MainActor
final class RoutineRun {
    private(set) var log: [String] = [], failed = false, interrupted = false
    var hasBegun: Bool { !log.isEmpty }

    func run(_ steps: [[String: Any]]) async {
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
        for step in steps {
            if waiting.count == Tools.maxSteps { guard await go() else { return } }
            waiting.append(step)
        }
        _ = await go()
    }
}
