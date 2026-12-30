import AppKit

/// Has the AI plan the steps of one saved routine afresh. The old ones stay until the new ones have worked.
@MainActor
final class Relearn: ObservableObject {
    static let shared = Relearn()

    /// What came of the one request it was asked for with.
    enum Result {
        case steps(Routine, front: String?)
        case unusable(String)
        /// Something else is going on by now.
        case stopped(String)
    }

    /// The words of the one under way.
    @Published private(set) var running: String?
    /// What to show about the last one.
    @Published private(set) var outcome: (words: String, text: String, isGood: Bool)?
    private var run: UUID?

    private static let note = "[The user wants the saved steps for this request planned afresh. Do it now as you usually would, without relying on how it was done before.]"

    /// It didn't even begin.
    func refuse(_ saved: SavedRoutine, _ why: String) { outcome = (saved.words, why, false) }
    func clearOutcome() { if outcome != nil { outcome = nil } }

    /// Something is under way or being said, so it can't begin now.
    var isBusy: Bool {
        let session = Session.shared, agent = Agent.shared
        return running != nil || !session.isFree || session.startedEarly || agent.isAtWork || agent.isChecking || session.micOn && Voice.shared.hasVoiceInProgress
    }

    /// Why the request wouldn't give steps to keep.
    static func problem(_ request: String) -> String? {
        if Routine.words(request).isEmpty { return "Write what it should do." }
        return Routine.isPointing(request) ? "Say what you mean without words like “this” or “again”. They mean something else every time." : nil
    }

    /// `phone`: where it was asked for, so that questions go there. Never through `submit`, which would run the old steps or a built-in command. Returns why it didn't start, if so.
    func start(_ saved: SavedRoutine, request: String, from phone: UUID? = nil) async -> String? {
        let request = SavedRoutine.trimmed(request), id = UUID()
        if let problem = Self.problem(request) { return problem }
        guard SavedRoutines.shared.all.contains(saved) else { return SavedRoutines.isGone }
        guard !isBusy else { return "\(AppName.current) is busy. Try again in a moment." }
        (running, run, outcome) = (saved.words, id, nil)
        let asked = Session.shared.lastRequest
        await Self.goBack(to: saved.front)
        guard Session.shared.lastRequest == asked, Session.shared.isFree else { finish(saved, .stopped("You went on to something else."), id); return nil }

        ReactionLog.shared.heard(request, from: phone)
        Speaker.shared.stop()
        Session.shared.isPhoneLocked = false
        Session.shared.beginDirectly("Relearning", for: phone, request: request, by: "settings")
        Session.shared.phase = .thinking
        Agent.shared.send(request, note: Self.note) { [weak self] in self?.finish(saved, $0, id) }
        if Session.shared.preference == nil, let rule = Agent.shared.supplied?.about { Session.shared.showPreference(Session.sent(rule)) }
        Meanwhile.shared.begin(request)
        return nil
    }

    private func finish(_ saved: SavedRoutine, _ result: Result, _ id: UUID) {
        guard run == id else { return }
        (running, run) = (nil, nil)
        let problem: String
        switch result {
        case .steps(let new, let front): problem = SavedRoutines.shared.replace(saved, with: new, front: front) ?? ""
        case .unusable(let why), .stopped(let why): problem = why
        }
        guard !problem.isEmpty else {
            outcome = (saved.words, "Relearned. The new steps are saved.", true)
            return Session.shared.mention("New steps saved")
        }
        let kept = problem == SavedRoutines.isGone ? problem + " It stays as it is now." : problem + " The old steps are still saved."
        outcome = (saved.words, kept, false)
        if case .stopped = result { return }   // the bar is about something else now
        Session.shared.reply = [Session.shared.reply, kept].compactMap { $0 }.joined(separator: "\n\n")   // shown, not read aloud
    }

    /// Puts the settings away, or the steps would be made for them, and goes to the app the old steps were for or the one used last.
    private static func goBack(to app: String?) async {
        guard BarController.isInApp else { return }
        for window in NSApp.windows where window.isVisible && window.styleMask.contains(.titled) { window.close() }
        if let app, let running = NSRunningApplication.runningApplications(withBundleIdentifier: app).first { running.activate() } else { BarController.shared.releaseFocus() }
        await AppControl.waitUntil(1) { NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid() }
    }
}
