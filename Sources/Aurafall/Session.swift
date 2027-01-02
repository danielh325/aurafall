import SwiftUI

enum Phase: Equatable {
    case idle
    case listening
    case thinking
    case acting(String)
    case asking(String)
    case confirming(String)
    case paused            // human took over
    case error(String)
}

struct ClickRipple: Identifiable, Equatable {
    let id = UUID()
    var at: CGPoint           // global CG points
}

/// Single source of truth for one assistant session, observed by the bar and overlay.
@MainActor
final class Session: ObservableObject {
    static let shared = Session()

    @Published var isOpen = false
    @Published var phase: Phase = .idle
    @Published var ripples: [ClickRipple] = []
    @Published var input = ""
    @Published var reply: String? { didSet { startReading() } }   // the latest, kept after it has gone from the screen
    @Published var replySize: CGFloat = 14
    @Published var transcript: [String] = []        // short log of what it did
    @Published private(set) var annotations: [Annotation] = []
    @Published private(set) var replyIsRead = false
    @Published var confirmRemaining: Double = 0
    private(set) var confirmLimit: Double = 0, confirmNeedsYes = false, confirmID: UUID?, confirmAsked = Date.distantPast, confirmWhat = ""
    @Published var micOn = false { didSet { if micOn != oldValue { chime() } } }
    @Published var startedEarly = false             // Claude has a head start, but the user may still be talking
    @Published var hoveredOverlayItem: UUID?        // the text box showing its × button
    var isPointerOnBar = false

    /// It says something itself about the next change of the microphone, so there is no sound for that one.
    var isWordEnough = false
    var playChime: (_ isListening: Bool) -> Void = { isListening in   // tests listen in
        guard BarController.isInApp else { return }   // nobody wants to hear the tests
        Task { await Chime.shared.play(isListening: isListening) }
    }
    private func chime() {
        defer { isWordEnough = false }
        guard !isWordEnough, AppSettings.shared.listeningSounds, !QuietHours.isNow() else { return }
        Voice.shared.tap.expectChime()
        playChime(micOn)
    }

    private var askContinuation: CheckedContinuation<String, Never>?
    private var confirmContinuation: CheckedContinuation<Bool, Never>?
    private var confirmTask: Task<Void, Never>?

    var statusLabel: String {
        switch phase {
        case .idle: startedEarly ? "Thinking" : notice ?? (!micOn ? "Ready" : VoiceCheck.shared.isOn ? VoiceCheck.shared.listensTo : "Listening")
        case .listening: "Listening"
        case .thinking: LiveGuide.shared.active ? "Live view · sharing screen" : "Thinking"
        case .acting(let what): what
        case .asking: "Waiting for you"
        case .confirming: "Review before I continue"
        case .paused: "You're in control"
        case .error: "Something went wrong"
        }
    }

    /// What it understood of a spoken request: shown in the empty bar until the reply is there, or for a moment if none comes.
    @Published private(set) var heardText: String?
    private var heardTask: Task<Void, Never>?
    static var heardAtLeast = 2.0   // tests wait less
    func showHeard(_ text: String) {
        heardTask?.cancel()
        heardText = text
        let end = Date() + Self.heardAtLeast
        heardTask = Task {
            while Date() < end || isWorking && visibleReply == nil {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                if !input.isEmpty { break }   // the next one is on its way
                if case .asking = phase { break }
            }
            heardText = nil
        }
    }
    private func hideHeard() { heardTask?.cancel(); if heardText != nil { heardText = nil } }
    /// What came of something the user taught, such as "Reused an existing Instagram tab". Only shown, never said, and gone a few seconds after the work is over.
    @Published private(set) var preference: String? { didSet { fadePreference() } }
    func showPreference(_ text: String?) { preference = text }
    static var preferenceTime: TimeInterval = 4   // tests wait less
    private var fading: Task<Void, Never>?
    private func fadePreference() {
        fading?.cancel()
        guard preference != nil else { return }
        fading = Task {
            var left = Self.preferenceTime
            while left > 0 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                if !isWorking, !isPointerOnBar { left -= 0.1 }
            }
            preference = nil
        }
    }
    static var savedRoutine: String { "⚡ " + tr("Saved routine") }
    /// The latest request in the user's words, which come before anything they taught.
    private(set) var currentRequest = ""
    /// A rule the app followed itself, and one that went to Claude with the request: whether it was followed is up to Claude.
    static func used(_ rule: TeachRule) -> String { "✓ " + tr("Used your rule: \(rule.wish)") }
    static func sent(_ rule: TeachRule) -> String { "✓ " + tr("Your rule went along: \(rule.wish)") }

    /// Shown for a moment where it otherwise says "Listening".
    @Published private(set) var notice: String?
    private var noticeTask: Task<Void, Never>?
    func mention(_ text: String) {
        noticeTask?.cancel()
        notice = text
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }

    var isWorking: Bool {
        switch phase { case .thinking, .acting, .confirming, .paused: true; default: false }
    }

    /// The bar has to be there in full. Otherwise it is only a pill.
    var hasSomethingToShow: Bool {
        if case .error = phase { return visibleReply != nil }   // said once it has been read
        return phase != .idle || micOn || startedEarly || notice != nil || heardText != nil || !input.isEmpty || visibleReply != nil || preference != nil
    }

    // MARK: User actions

    func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input = ""
        if let question = LiveGuide.question(text) {
            LiveGuide.shared.start(question)
            return
        }
        submit(text)
    }

    /// `phone` asked for it, so that is where the answer goes; nil is the user at the Mac.
    /// `isCalled`: said right after its name or the button, and not just overheard later in a conversation. `note`: what Claude should know besides. `byOwner`: it was their voice for sure, which is what unlocking takes.
    func submit(_ text: String, from phone: UUID? = nil, note: String? = nil, byOwner: Bool = false, isSpokenHere: Bool = false, isCalled: Bool = false) {
        let spoken = TimingLog.shared.takeSpoken()
        LiveGuide.shared.cancel()
        if confirmID != nil, !Voice.isGoodbye(text) {   // also about what a phone asked for
            switch settles(text) {
            case true?: return
            case nil where isReadingAnswer: resolveConfirm(false)   // they went on talking, so it was more than an answer
            case nil:
                Task { if await !settlesOnceUnderstood(text) { TimingLog.shared.spoke(until: spoken); submit(text, from: phone, note: note, byOwner: byOwner, isSpokenHere: isSpokenHere, isCalled: isCalled) } }
                return
            case false?: break
            }
        }
        (phoneAsked, headStartJoined) = (phone != nil || isPhoneWork, .distantPast)
        PhoneLink.shared.origin = phone
        if phone == nil { isPhoneLocked = false }
        ReactionLog.shared.heard(text, from: phone)
        if obeyStop(text) { return }
        if Voice.isGoodbye(text) { return leave(aloud: isSpokenHere) }
        defer { if Voice.endsInGoodbye(text) { leave(aloud: isSpokenHere) } }   // "open Notes, bye Jarvis"
        if learnTaste(text) { return }
        if let told = ReactionLog.shared.takeAnswer() { return settle(text, told) }
        Speaker.shared.stop()
        (lastRequest, hasAskedMeanwhile) = (Date(), true)
        ComputerControl.shared.requestWasSent()
        if isOpen { BarController.shared.releaseFocus() }   // typed or spoken, what follows must reach the user's app
        if let rest = Unlock.rest(of: text), unlocker.isLocked || isFree { return unlock(text, then: rest, from: phone, byOwner: byOwner, spoken: spoken) }
        if let c = askContinuation {
            askContinuation = nil
            phase = .thinking
            c.resume(returning: text)
            return
        }
        TimingLog.shared.begin(text, from: phone, spokenUntil: spoken)
        dismiss { _ in true }
        reply = nil
        currentRequest = text
        if Agent.shared.opened.isEmpty { preference = nil }   // else it is about what was opened while they were still talking
        if Self.isComplaint(text), let last = lastRoutine, Date().timeIntervalSince(last.at) < 60 { Routine.forget(last.request) }
        else if Self.isComplaint(text), let last = SavedRoutines.shared.lastLearned, Date().timeIntervalSince(last.at) < 60 { Routine.forget(last.request) }
        lastRoutine = nil
        Performance.trace.emitEvent("Route")
        if isFree, QuickRoute.dictation(text) == nil, let number = TaskShortcut.number(in: text) {   // a shortcut's number, said or typed alone
            ReactionLog.shared.chose("task shortcut")
            TimingLog.shared.chose("task shortcut")
            Agent.shared.cancelEarly()
            return TaskShortcuts.shared.start(number, said: text, from: phone)
        }
        if let quick = quickRoutes(text) {
            ReactionLog.shared.chose("shortcut", apps: quick.compactMap { if case .openApp(let app) = $0 { app } else { nil } })
            TimingLog.shared.chose("built-in command")
            Agent.shared.cancelEarly()
            Agent.shared.dropCheck()
            return run(quick, text)
        }
        // A missing or invalid literal must not fall through to a routine or the agent.
        if isFree, QuickRoute.dictation(text) != nil {
            Agent.shared.cancelEarly()
            return finish(text, "Give me one line to type.", spoken: false)
        }
        if let routine = Routine.replay(text), !ReactionLog.shared.knowsBetter(text), !isWorking, !(phoneAsked && routine.pressesReturn) {   // that may send something, so Claude has another look
            ReactionLog.shared.chose("routine")
            TimingLog.shared.chose("saved routine")
            currentRequest = routine.source   // what the user taught goes by that, not by a phrase like "morning setup"
            Agent.shared.cancelEarly()
            Agent.shared.dropCheck()
            Meanwhile.shared.begin(text, mayBeLong: false, meant: .known)   // it has the steps already
            return run(routine, text)
        }
        phase = .thinking
        Agent.shared.send(text, note: note)
        if preference == nil, let rule = Agent.shared.supplied?.about { preference = Self.sent(rule) }
        Meanwhile.shared.begin(text, meant: isCalled ? .called : phone == nil && !isSpokenHere ? .typed : nil)
    }

    /// The same for a step the app does by itself, without Claude.
    func beginDirectly(_ label: String, for phone: UUID?, request: String = "", by how: String = "scheduled") {
        LiveGuide.shared.cancel()
        (phoneAsked, headStartJoined) = (phone != nil, .distantPast)
        PhoneLink.shared.origin = phone
        (lastRequest, hasAskedMeanwhile) = (Date(), !request.isEmpty)
        ComputerControl.shared.requestWasSent()
        TimingLog.shared.begin(request, from: phone, by: how)
        if how == "scheduled" { TimingLog.shared.chose("scheduled") }
        dismiss { _ in true }
        (reply, lastRoutine, preference, currentRequest) = (nil, nil, nil, request)
        BarController.shared.reveal()
        phase = .acting(label)
    }

    /// Something the user scheduled earlier. Nobody may be looking, so `TaskScheduler` makes everything risky wait for a yes.
    func begin(_ task: String, note: String, for phone: UUID?) {
        LiveGuide.shared.cancel()
        (phoneAsked, headStartJoined) = (phone != nil, .distantPast)
        PhoneLink.shared.origin = phone
        (lastRequest, hasAskedMeanwhile) = (Date(), false)
        ComputerControl.shared.requestWasSent()
        TimingLog.shared.begin(task, from: phone, by: "scheduled")
        dismiss { _ in true }
        (reply, lastRoutine, preference, currentRequest) = (nil, nil, nil, task)
        phase = .acting("Starting your task")
        Agent.shared.send(task, note: note)
    }

    /// Unlocks the Mac, then does what else was asked for. Never through Claude, so nothing it reads can make it do that.
    /// Work under way goes on: it may be what the Mac has to be unlocked for.
    private func unlock(_ text: String, then rest: String, from phone: UUID?, byOwner: Bool, spoken: Date?) {
        let asked = lastRequest, stopsBefore = stops, label = Phase.acting("Unlocking"), wasFree = isFree
        ReactionLog.shared.chose("shortcut")
        Agent.shared.cancelEarly()
        if wasFree { (reply, phase) = (nil, label) }
        Task {
            guard stops == stopsBefore else { return }
            // Anyone else never gets as far as `unlock`, which looks again whether the Mac is locked: it may be by then.
            let problem = byOwner ? await unlocker.unlock() : !unlocker.isLocked ? nil : unlocker.refusal
            guard lastRequest == asked, stops == stopsBefore, !wasFree || phase == label else { return }   // on to something else, or stopped
            if wasFree { phase = .idle }
            if problem == nil, !rest.isEmpty { TimingLog.shared.spoke(until: spoken); return submit(rest, from: phone) }
            finish(text, problem ?? Unlock.done)
        }
    }
    var unlocker = Unlock.shared   // tests use a pretend Mac
    /// How often "stop" was said, so that it also counts for what is only about to begin.
    private(set) var stops = 0

    /// A phone's request is part of the work under way, so whoever asks for something meanwhile, every confirmation takes a yes until all of it is over.
    private var phoneAsked = false
    /// The last request came through a locked phone, which anybody near it could have said. Then it always asks, whatever is chosen, and a yes takes the phone's owner.
    var isPhoneLocked = false
    private var isPhoneWork: Bool { phoneAsked && (!isFree || Agent.shared.isAtWork || Date() < max(phoneWorkMayGoOn, headStartJoined)) }
    /// Until then Claude may still begin on a message, although nothing shows it.
    var phoneWorkMayGoOn = Date.distantPast
    /// A head start ends Claude's check of what the phone asked for, before the request it belongs to is complete.
    private var headStartJoined = Date.distantPast
    private static let longestRequest: TimeInterval = 60

    /// Nothing is under way and Claude isn't waiting for an answer, so what the user says is a new request.
    var isFree: Bool { askContinuation == nil && !isWorking }
    var canAnnounceAgentAlert: Bool {
        isFree && !startedEarly && input.isEmpty && !Agent.shared.isChecking && (!micOn || !Voice.shared.hasVoiceInProgress)
    }

    /// Gives Claude a head start on what the user has probably finished saying.
    func startEarly(_ text: String, note: String? = nil) {
        guard isFree, !isInstant(text), Routine.replay(text) == nil || ReactionLog.shared.knowsBetter(text) else { return }   // no need for the AI
        if isPhoneWork { headStartJoined = Date() + Self.longestRequest }
        Agent.shared.startEarly(text, note: note)
    }

    /// What to do at once for this text, or nil if it needs Claude (or answers a question Claude asked).
    /// `isSaying`: they may not be done yet.
    func quickRoutes(_ text: String, isSaying: Bool = false) -> [QuickRoute]? {
        guard isFree else { return nil }
        if QuickRoute.dictation(text) != nil { return QuickRoute.parse(text, appNamed: { _ in nil }).map { [$0] } }
        guard !ReactionLog.shared.knowsBetter(text) else { return nil }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if let known = QuickRoute.chain(text, inBrowser: Browser(rawValue: front) != nil, lastScroll: recentScroll, appNamed: AppControl.installedName) { return known }
        // What they taught goes first, and whoever is at a phone may not see that window.
        guard !phoneAsked, let name = QuickRoute.named(text), Routine.replay(text) == nil, PressByName.find(name, isSaying: isSaying) != nil else { return nil }
        return [.pressNamed(name)]
    }

    /// Whether this can be done without Claude.
    func isInstant(_ text: String) -> Bool {
        if isFree, QuickRoute.dictation(text) != nil { return true }
        return asksToStop(text) || Voice.isGoodbye(text) || isTasteComment(text) || Unlock.rest(of: text) == "" || (isFree && TaskShortcut.number(in: text) != nil) || quickRoutes(text, isSaying: true) != nil || (isFree && Routine.replay(text)?.isWhole(text) == true && !ReactionLog.shared.knowsBetter(text))
    }

    private var lastRoutine: (request: String, at: Date)?
    static func isComplaint(_ text: String) -> Bool {
        text.range(of: #"^\W*(?:no|nope|wrong|not|undo|that'?s\s+(?:not|wrong)|that\s+(?:is\s+(?:not|wrong)|didn'?t))\b|^(?:不对|不是|错了|撤销|搞错)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Does again what Claude did for the same words before. If a step fails, Claude takes over.
    private func run(_ routine: Routine, _ text: String) {
        phase = .acting("Working")
        let agent = Agent.shared
        agent.openFirst(of: routine.source)
        let turn = agent.turn
        Task {
            let steps = RoutineRun()
            await Tools.$turn.withValue(turn) {
                await steps.run(routine.steps(besides: QuickRoute.openings(in: routine.source, appNamed: AppControl.installedName)), for: routine.source)
            }
            guard turn == agent.turn else { return }   // stopped meanwhile
            if steps.interrupted { phase = .idle; return }
            if steps.declined {
                finish(text, "Okay, I didn't do it.")
                phase = .idle
                return
            }
            if steps.failed {
                agent.note("ran the usual steps for the next request, but one failed:\n\(steps.log.joined(separator: "\n"))")
                phase = .thinking
                agent.send(text)
                if steps.hasBegun { RoutineTrace.spoil() }   // the AI only does the rest, and that alone is no routine
                SavedRoutines.shared.failed(text)   // after that, as it knows what the user means by these words
                return
            }
            lastRoutine = (text, Date())
            SavedRoutines.shared.used(text)
            if preference == nil { preference = Self.savedRoutine }
            finish(text, routine.say)
            phase = .idle
            OwnTabs.jobEnded(nil)
        }
    }

    /// Shows, speaks and remembers the outcome of something done without Claude.
    func finish(_ text: String, _ outcome: String, spoken: Bool = true) {
        let outcome = Language.of(text).isChinese ? Language.zh.own(outcome) : outcome   // answered in the language it was asked in
        reply = outcome
        // Keep the body out of notes sent with later agent requests.
        let summary = QuickRoute.dictation(text) == nil ? text : "[dictation]"
        log("You: \(summary)")
        Agent.record("User: \(summary)")
        Agent.record("Aurafall: \(outcome)")
        Agent.shared.note("\"\(summary)\" → \(outcome)")
        if spoken || PhoneLink.shared.origin != nil { Speaker.shared.say(outcome) }   // on the phone nobody sees it happen
    }

    /// For "again" and "a little more", which only make sense just after a scroll.
    private var lastScroll: (pixels: Int, at: Date)?
    private var recentScroll: Int? { lastScroll.flatMap { Date().timeIntervalSince($0.at) < 15 ? $0.pixels : nil } }

    private func run(_ steps: [QuickRoute], _ text: String) {
        if case .scroll(let pixels) = steps.last { lastScroll = (pixels, Date()) } else { lastScroll = nil }
        phase = .acting(steps[0].label)
        let request = lastRequest, opened = Agent.shared.opened   // while the user was still talking
        Task {
            var done: [String] = []
            do {
                if !opened.isEmpty { try await Agent.shared.finishOpening() }
                for (i, step) in steps.enumerated() {
                    guard request == lastRequest, case .acting = phase else {
                        if request == lastRequest, phase == .paused { phase = .idle }
                        return
                    }
                    if phoneAsked, let what = step.needsYes(PhoneLink.shared.language) {
                        let asked = lastRequest
                        guard await confirm(what, kinds: step.confirmKinds(what), seconds: AppSettings.shared.confirmSeconds) else {
                            Agent.shared.note("\"\(text)\" → the user didn't agree to this, so it was not done: \(what)")
                            guard lastRequest == asked, phase == .thinking else { return }   // stopped, or on to something else
                            finish(text, (done + [PhoneLink.shared.language.own("Okay, I didn't do it.")]).joined(separator: " "))
                            phase = .idle
                            return
                        }
                        if isOpen { BarController.shared.releaseFocus() }   // the yes may have been a click on the bar
                    }
                    // The last app is opened again, as they may have clicked elsewhere since.
                    if opened.contains(step), let place = step.place, step.isSite || steps.dropFirst(i + 1).first.map(opened.contains) == true {
                        done.append("Opened \(place).")
                        continue
                    }
                    phase = .acting(step.label)
                    let control = ComputerControl.shared, generation = control.generation
                    TimingLog.shared.place(step)
                    let timed = TimingLog.shared.move(step.name), result: String
                    do { result = try await ComputerControl.$expectedGeneration.withValue(generation) { try await step.run() } } catch { timed(false); throw error }
                    timed(true)
                    try control.check(generation)
                    done.append(result)
                    if case .openURL = step, step != steps.last { await AppControl.waitUntil(1.5) { Browser.isFront } }
                }
                let isSpoken = steps.contains(where: \.isSpoken), (brief, rule) = TeachRules.shared.brief(for: text)
                if isSpoken, brief != .full, let rule, preference == nil { preference = Self.used(rule) }
                finish(text, done.map(Language.of(text).own).joined(separator: " "), spoken: isSpoken && brief == .full)
                if isSpoken, brief == .done, PhoneLink.shared.origin == nil { Speaker.shared.say(Language.of(text).own("Done.")) }
            } catch is CancellationError {
                if request == lastRequest, phase == .paused { phase = .idle }
                return
            } catch ToolError.failed(let why) where steps[done.count].claudeCanRetry && QuickRoute.dictation(text) == nil {
                guard case .acting = phase else { return }   // stopped meanwhile
                Agent.shared.note("tried shortcuts for the next request. Done: \(done.isEmpty ? "nothing" : done.joined(separator: " ")) Then: \(why)")
                phase = .thinking
                Agent.shared.send(text)
                Meanwhile.shared.begin(text, meant: .known)
                return
            } catch {
                reply = (error as? ToolError)?.message ?? error.localizedDescription
                Speaker.shared.say(reply)
            }
            if case .acting = phase { phase = .idle }
        }
    }

    /// Something is under way that "stop" can end, if only a question, a check of the last result or background agents.
    var isBusy: Bool { !isFree || Agent.shared.isChecking || !AgentJobs.shared.running.isEmpty }

    /// "No, that's wrong. Stop." counts too, but only while there is something to stop.
    func asksToStop(_ text: String) -> Bool {
        let lastSentence = text.split { ".!?。！？".contains($0) }.last.map(String.init) ?? ""
        return Voice.isStopCommand(text) || (isBusy && Voice.isStopCommand(lastSentence))
    }

    /// Never leaves "stop" to Claude, which would take it for the next request.
    private func obeyStop(_ text: String) -> Bool {
        guard asksToStop(text) else { return false }
        stops += 1
        Agent.shared.cancelEarly()
        if isBusy { AgentJobs.shared.cancelAll(); stop() } else { Speaker.shared.stop() }
        return true
    }

    /// "Too long" while something waits for a yes: it goes on waiting, as that was no answer.
    func keepComment(_ text: String) -> Bool {
        guard case .confirming(let what) = phase, Teaching.isCorrection(text) else { return false }
        Teaching.shared.correct(text, request: transcript.last { $0.hasPrefix("You: ") }.map { String($0.dropFirst(5)) } ?? what, reply: what)
        Speaker.shared.say("Got it. I'm still waiting for a yes or a no.")
        return true
    }

    /// "Perfect" asks for nothing, so Claude only hears of it with the next request.
    private func settle(_ text: String, _ told: String) {
        Agent.shared.cancelEarly()
        Agent.shared.note("the user said \"\(text)\" about the last result")
        reply = told
        Speaker.shared.say(told)
    }

    /// "Too long", right after a reply. Kept at once, without Claude.
    private func learnTaste(_ text: String) -> Bool {
        guard isTasteComment(text), let asked = transcript.last(where: { $0.hasPrefix("You: ") })?.dropFirst(5), let told = reply else { return false }
        Agent.shared.cancelEarly()
        if !ReactionLog.shared.learnsLength(from: text) { Teaching.shared.correct(text, request: String(asked), reply: told) }
        reply = "Got it."
        Speaker.shared.say(reply)
        return true
    }
    private func isTasteComment(_ text: String) -> Bool { isFree && reply?.isEmpty == false && transcript.contains { $0.hasPrefix("You: ") } && Teaching.isCorrection(text) }

    /// "Bye" puts the bar away and ends the listening. Work under way carries on, but nothing that still needed the user's word.
    /// `aloud`: it was said at the Mac, so it says bye back.
    func leave(aloud: Bool = false) {
        hideHeard()
        let saysBye = aloud && Speaker.shared.answersToItsName && !Voice.isScreenLocked()
        isWordEnough = saysBye && micOn
        defer { if saysBye { Speaker.shared.sayGoodbye() } }   // last, as leaving silences it
        switch phase {
        case .asking, .confirming: return stop()
        default: break
        }
        Voice.shared.stop()
        Speaker.shared.stop()
        if !isWorking { isOpen = false }   // Esc Esc still stops what is under way
        BarController.shared.hide()
    }

    /// Stops everything immediately: agent, pending prompts, overlays.
    func stop() {
        stops += 1
        hideHeard()
        unlocker.stop()
        LiveGuide.shared.cancel()
        ComputerControl.shared.interruptInput()
        Performance.trace.emitEvent("Stop")
        if isWorking { AgentJobs.shared.cancelAll() }   // stopping mid-task means everything; just closing the bar doesn't
        Agent.shared.stop()
        OwnTabs.forget()
        Voice.shared.stop()
        Speaker.shared.stop()
        resolveConfirm(false)
        if let c = askContinuation { askContinuation = nil; c.resume(returning: "[The user stopped the session.]") }
        dismiss { _ in true }
        phase = .idle
        isOpen = false
        BarController.shared.hide()
    }

    // MARK: Agent-driven prompts

    func ask(_ question: String) async -> String {
        reply = question
        phase = .asking(question)
        Speaker.shared.say(question)
        BarController.shared.reveal()
        BarController.shared.focusInput()
        return await withCheckedContinuation { askContinuation = $0 }
    }

    /// Whether the user has asked for something, if only by typing, since the scheduled task under way began.
    private(set) var hasAskedMeanwhile = false
    /// Whether somebody is in the middle of a conversation with it, at the Mac or on a phone.
    lazy var isTalkedTo: () -> Bool = { [unowned self] in micOn || hasAskedMeanwhile || PhoneLink.shared.isTalkedTo }

    /// Shows a countdown; resolves true when it elapses or the user taps Continue, false on Cancel.
    /// Whoever asked by phone may not be looking, and nobody is once the user has left, so then it takes a yes, and no answer is a no.
    /// Whether what waits for a yes is a task to schedule, read back as a whole. See `TaskAnswer`.
    private(set) var confirmsTask = false

    /// How strict a step is where the user is now: at the Mac, or on a phone or away.
    func confirmLevel(for kinds: Set<ConfirmKind>) -> ConfirmKind.Level {
        let isFar = phoneAsked || PhoneLink.shared.origin != nil || Away.isUserGone()
        let level = kinds.isEmpty ? (isFar ? .ask : .countdown) : AppSettings.shared.confirmLevel(for: kinds, at: isFar ? .far : .mac, isLocked: isPhoneLocked)
        return level == .countdown && !isCountdownSeen ? .ask : level
    }
    /// It goes ahead by itself, so somebody has to be able to say no.
    private var isCountdownSeen: Bool { PhoneLink.shared.origin.map(PhoneLink.shared.showsCountdown) ?? !Away.isUserGone() }

    /// `takesYes`: true if only a yes will do, false if it may go ahead by itself, whoever asked. `spoken`: the question as it is said, if not "Should I go ahead?" and the description.
    /// `kinds`: what it is, so that the user's own choice in Settings › Confirmations counts.
    func confirm(_ description: String, kinds: Set<ConfirmKind> = [], seconds: Double, takesYes: Bool? = nil, asTask: Bool = false, spoken: String? = nil) async -> Bool {
        let level = confirmLevel(for: kinds)
        if takesYes == nil, TaskScheduler.shared.isActing, await TaskScheduler.shared.isCovered(description) { return true }   // agreed to when it was scheduled
        // A task that has one agreed message may send no other, whatever is chosen.
        if takesYes == nil, level == .never, !TaskScheduler.shared.isActing || !TaskScheduler.shared.hasMessage { return true }
        if takesYes == nil, TaskScheduler.shared.isActing, !isTalkedTo() { return false }   // nobody has woken it, so it doesn't start asking
        resolveConfirm(false)   // only one at a time
        confirmsTask = asTask
        let isTask = TaskScheduler.shared.isActing
        let needsYes = takesYes ?? (isTask || level == .ask), seconds = !needsYes ? seconds : isTask ? TaskScheduler.confirmSeconds : PhoneLink.confirmSeconds
        (confirmLimit, confirmNeedsYes, confirmID, confirmAsked, confirmWhat) = (seconds, needsYes, UUID(), Date(), description)
        (confirmsStrictly, isReadingAnswer) = (kinds.contains(where: \.isStrict), false)
        phase = .confirming(description)
        confirmRemaining = seconds
        if needsYes { Speaker.shared.say(spoken ?? "\(Language.of(description, expecting: PhoneLink.shared.language).own("Should I go ahead?")) \(description)") }
        BarController.shared.reveal()   // it goes ahead by itself, so the user has to see it
        if !needsYes { Hotkey.shared.setTabCaptured(true) }   // two minutes is long enough to press Tab for something else
        confirmTask?.cancel()
        confirmTask = Task { [weak self] in
            while let self, self.confirmRemaining > 0 {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
                if !self.isReadingAnswer { self.confirmRemaining = max(0, self.confirmRemaining - 0.1) }
            }
            self?.resolveConfirm(!needsYes && self?.isCountdownSeen == true)
        }
        return await withCheckedContinuation { confirmContinuation = $0 }
    }

    /// Only a plain yes counts for what waits, see `ConfirmKind.isStrict`.
    private(set) var confirmsStrictly = false
    /// Claude is being asked what the user meant. Nothing counts down meanwhile.
    @Published private(set) var isReadingAnswer = false

    /// What somebody says while a step waits. True if that was only an answer, false if there is a request in it (then the step is off), nil if it takes longer to tell.
    func settles(_ text: String) -> Bool? {
        guard confirmID != nil, !asksToStop(text) else { return false }
        if keepComment(text) { return true }   // "too long" is neither
        if confirmsTask {
            let answer = TaskAnswer.read(text)
            if answer == .yes, !confirmsStrictly || ConfirmAnswer.quick(text, isStrict: true) == .yes { return settle(.yes) }
            if answer == .no || answer == .change { return settle(answer == .no ? .no : .change) }
        }
        return ConfirmAnswer.quick(text, isStrict: confirmsStrictly).map(settle)
    }

    /// The same for what isn't plain. The step may be over by then, and what was said with it.
    func settlesOnceUnderstood(_ text: String) async -> Bool {
        guard let id = confirmID, case .confirming(let step) = phase else { return false }
        isReadingAnswer = true
        let answer = await ConfirmAnswer.read(text, about: step, isStrict: confirmsStrictly)
        guard confirmID == id else { return answer != .change }
        isReadingAnswer = false
        return settle(answer)
    }

    private func settle(_ answer: ConfirmAnswer) -> Bool {
        switch answer {
        case .yes: resolveConfirm(true)
        case .no: resolveConfirm(false)
        case .change: resolveConfirm(false); return false
        case .unclear: if confirmNeedsYes { Speaker.shared.say(PhoneLink.shared.language.own(TaskScheduler.unclear)) }   // a countdown just goes on
        }
        return true
    }

    func resolveConfirm(_ approved: Bool) {
        confirmTask?.cancel()
        Hotkey.shared.setTabCaptured(false)
        guard let c = confirmContinuation else { return }
        (confirmContinuation, confirmID, isReadingAnswer) = (nil, nil, false)
        PhoneLink.shared.questionIsOver()
        phase = approved ? .acting("Continuing") : .thinking
        c.resume(returning: approved)
    }

    // MARK: Text that goes away once it has been read

    /// What the bar shows: the last reply, unless it has been read or a box on the screen says it already.
    var visibleReply: String? { replyIsRead || reply?.isEmpty != false || annotations.contains { $0.text == reply } ? nil : reply }

    private var reading: Task<Void, Never>?
    private(set) var lastRequest = Date()
    private var frontApp: pid_t?
    static var readingTime = Pointing.readingTime
    static var find: (Annotation) -> CGRect? = { a in a.element.flatMap { AX.visibleFrame($0, in: a.around) } }
    private static let afterSpeech = 1.5, awayAfter: TimeInterval = 60

    func point(at new: Annotation) {
        var new = new
        new.fontSize = replySize
        new.box.size = Pointing.size(of: new)
        // Not under the mouse either, or the box would catch the user's next click.
        let mouse = CGEvent(source: nil)?.location ?? .zero
        annotations = Pointing.arrange(annotations + [new], avoiding: [BarController.shared.frame, CGRect(x: mouse.x - 20, y: mouse.y - 20, width: 40, height: 40)])
        frontApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
        startReading()
    }

    /// Takes drawings away. What they said counts as read, so it doesn't turn up under the bar instead.
    func dismiss(_ isGone: (Annotation) -> Bool) {
        let left = annotations.filter { !isGone($0) }
        guard left.count < annotations.count else { return }
        if annotations.contains(where: { $0.text == reply }), !left.contains(where: { $0.text == reply }) { replyIsRead = true }
        annotations = left
        hoveredOverlayItem = nil
    }

    /// Shows what there is to read, and takes it all away after the time that needs. Also brings back the last reply.
    func startReading() {
        reading?.cancel()
        if replyIsRead { replyIsRead = false }
        guard reply?.isEmpty == false || !annotations.isEmpty else { return }
        let texts = Set([reply] + annotations.map(\.text)).compactMap { $0 }
        reading = Task {
            var left = Self.readingTime(texts.joined(separator: " "))
            while left > 0 || Speaker.shared.isSpeaking {
                let tick = isAlone ? 1 : annotations.isEmpty ? 0.5 : 0.1   // often enough to follow a page that scrolls
                try? await Task.sleep(for: .seconds(tick))
                if Task.isCancelled { return }
                followTargets()
                if canBeRead { left -= tick }
                if Speaker.shared.isSpeaking { left = max(left, Self.afterSpeech) }
            }
            dismiss { _ in true }
            replyIsRead = true
        }
    }

    /// The clock stands still while there is more to come, while the mouse rests on the text and while nobody is there.
    private var canBeRead: Bool {
        isFree && !isPointerOnBar && hoveredOverlayItem == nil && !NSWorkspace.shared.isVoiceOverEnabled && !isAlone
    }
    /// Nothing is under way and nobody has touched the Mac for a while, so what is shown can stay there for hours.
    private var isAlone: Bool { isFree && Date().timeIntervalSince(max(lastRequest, ComputerControl.shared.lastHumanInput)) >= Self.awayAfter }

    /// Drawings move along when a page scrolls or a window moves, and go when what they show is gone.
    private func followTargets() {
        guard !annotations.isEmpty else { return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if front != frontApp {   // the user went to another app
            frontApp = front
            dismiss { a in a.element.map(AX.pid) != front }
        }
        var gone: Set<UUID> = []
        let moved = annotations.map { a -> Annotation in
            guard a.element != nil else { return a }
            guard let now = Self.find(a) else { gone.insert(a.id); return a }
            var a = a
            a.box = a.box.offsetBy(dx: now.minX - a.target.minX, dy: now.minY - a.target.minY)
            a.target = now
            return a
        }
        if !gone.isEmpty { return dismiss { gone.contains($0.id) } }
        guard moved != annotations else { return }
        let fits = moved.allSatisfy { a in !a.needsPlace || Pointing.screens.contains { $0.free.contains(a.box) } }
        annotations = fits ? moved : Pointing.arrange(moved, avoiding: [BarController.shared.frame])
    }

    func log(_ line: String) {
        transcript = Array((transcript + [line]).suffix(50))
    }
}

extension String {
    /// Strips markdown so replies render as plain text (headings, bullets, emphasis, code, links).
    /// Nothing but dots, other punctuation and spaces, such as "…". A voice makes an odd noise of that, so it counts as silence.
    var isWordless: Bool { unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines).contains($0) } }

    var plainText: String {
        var s = self
        for (pattern, template) in [
            (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),                 // [text](url) → text
            (#"(?m)^\s{0,3}(#{1,6}|>|[-*+]|\d+[.)])\s+"#, ""),  // headings, quotes, bullets, numbers
            (#"(\*\*|__|\*|`+|~~)"#, ""),                       // emphasis and code marks
        ] {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
