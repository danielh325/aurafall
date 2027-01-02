import AVFAudio
import Network
import UserNotifications
import UIKit

/// The one conversation with the Mac, also while the app isn't open.
@Observable final class Phone {
    static let shared = Phone()

    /// How long to stay awake for a reply. Nothing can wake the app later: that would take push notifications.
    static let patience: TimeInterval = 1_800
    private static let confirmLimit: TimeInterval = 120   // then the Mac takes it as no
    private static let stopLimit: TimeInterval = 20
    private static let speechLimit: TimeInterval = 15
    private static let settling: TimeInterval = 1.5
    private static let samePress: TimeInterval = 0.6
    private static let tail = Duration.milliseconds(200)

    private(set) var ui = Ui() { didSet { if ui != oldValue { followUi() } } }
    /// How loud it is while listening, from 0 to 1.
    private(set) var level = 0.0
    /// What the user is about to speak or type.
    var language = Lang(rawValue: UserDefaults.standard.string(forKey: "language") ?? "") ?? (Locale.preferredLanguages.first?.hasPrefix("zh") == true ? .zh : .en) {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: "language") }
    }
    var automatic = UserDefaults.standard.object(forKey: "automatic") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automatic, forKey: "automatic") }
    }
    var requestLanguage: Lang { automatic && ui.state?.auto == true ? .auto : language }
    var asksToListen = false
    private var microphoneReady = false
    var sharedPair: PairingLink?
    private(set) var personalWake = PersonalWake.load()
    private(set) var practicingWake = false
    private var recovery = MicRecovery.idle
    var pausedForCall: Bool { ui.pausedForCall }
    var checkGreetings = false {
        didSet { if !checkGreetings { checkingName?.cancel(); checkingName = nil } }
    }
    private var checkingName: Task<Void, Never>?
    private var listeningLoop: Task<Void, Never>?
    private var lastInteraction = uptime()
    private(set) var alerts: [CompletionAlert] = saved("alerts") ?? [] { didSet { save(alerts, as: "alerts") } }
    private(set) var tally: Tally = saved("tally") ?? Tally() { didSet { save(tally, as: "tally") } }
    var diary = Diary()
    /// Not nil while the page that teaches the Mac the voice is open. Then nothing else uses the microphone or talks.
    private(set) var training: Training?
    private(set) var controls: Controls?
    private var notifying: Task<Void, Never>?
    private(set) var acceptedCount = 0

    /// Whether the app is open.
    var isInFront = false {
        didSet {
            if isInFront && !oldValue {
                readVault()
                let expired = backgroundExpired
                backgroundExpired = false
                checkConnection(returned: expired)
                deliverAlerts()
            }
            if !isInFront && oldValue {
                Task {
                    await planRefresh()
                    #if DEBUG
                    if ProcessInfo.processInfo.environment["JARVIS_NEWS"] != nil { await refresh() }   // simulators have no background tasks
                    #endif
                }
            }
            followUi()
        }
    }

    /// When the app last became active. What was said before that could be anybody's, because the iPhone may have been locked.
    private var activeSince: TimeInterval = 0

    private let sound = Sound()
    private let island = Island()
    private var narrator = Narrator()
    var mac: Mac?
    private var following: Task<Void, Never>?
    private var talking: Task<Void, Never>?
    private var talkingEnded: TimeInterval = 0
    private var outgoing: Task<Void, Never>?
    private var speaking: Task<Void, Never>?
    private var lines = 0 { didSet { ui.isSpeaking = lines > 0 } }
    private var patienceTimer: Task<Void, any Error>?
    private var lease = UIBackgroundTaskIdentifier.invalid
    private var backgroundExpired = false
    private var link = EventLink()
    private var lastReply: Line?
    /// The last request was spoken, so the reply is too, wherever the phone is.
    private var isAloud = false
    /// iOS stopped the app since then. Whoever opens it later may not expect to hear anything, so the reply keeps to the silent switch.
    private var hasSlept = false
    /// Why the Mac couldn't answer the last try, if it said so.
    private var macProblem: String?

    private init() {
        readVault()
        island.onDismiss = { [weak self] in self?.endHandsFree() }
        sound.onResume = { [weak self] allowed in
            guard let self, self.recovery == .interrupted else { return }
            self.recovery.ended(allowed: allowed)
            if !allowed {
                self.ui.pausedForCall = false
                self.ui.notice = Notice(text: String(localized: "Listening stopped. Tap the waveform to restart."))
            } else { self.tryResuming() }
        }
        sound.onLoss = { [weak self] in self?.loseSound(toOther: $0) }
        Task {
            var previous: NWPath?
            for await path in NWPathMonitor() {
                defer { previous = path }
                guard path.status == .satisfied else { continue }
                if previous != nil && previous != path { checkConnection(returned: true) }
                hurry()
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.activeSince = uptime(); self?.deliverAlerts() } }
    }

    /// Not only at the start: between a restart of the iPhone and its first unlock, the Keychain can't be read yet.
    private func readVault() {
        guard mac == nil, pending == nil, let paired = Vault.load() else { return }
        if paired.aiConsentV2 == true { use(paired) } else { pending = paired }
    }

    private func update(_ change: (inout Ui) -> Void) {
        var new = ui
        change(&new)
        ui = new
    }

    /// iOS stops an app that isn't open, unless it has a reason to go on.
    private func followUi() {
        tryResuming()
        let expired = backgroundExpired && !ui.handsFree
        keepRunning(ui.isBusy && !backgroundExpired)
        island.show(isAloud || ui.handsFree || ui.pausedForCall ? ui.activity : nil, isLast: expired && !ui.pausedForCall)
        if isInFront || ui.isBusy || ui.handsFree { connect() } else if following != nil {
            following?.cancel()
            following = nil
            link.reset()
            ui.isConnected = false
        }
    }

    private func keepRunning(_ on: Bool) {
        if on && lease == .invalid { lease = UIApplication.shared.beginBackgroundTask { [weak self] in self?.fallAsleep() } }
        if !on && lease != .invalid {
            UIApplication.shared.endBackgroundTask(lease)
            lease = .invalid
        }
    }

    /// That's only for about half a minute. From then on the Lock Screen says that the reply takes opening the app.
    private func fallAsleep() {
        hasSlept = !ui.handsFree
        backgroundExpired = true
        if isAloud && !ui.handsFree && !pausedForCall, let activity = ui.activity { island.show(activity, isLast: true) }
        // Expiration belongs to this lease. Never end a newer request's lease.
        keepRunning(false)
    }

    // MARK: Pairing

    private(set) var pending: Paired?

    func acceptPrevious() {
        guard var paired = pending else { return }
        paired.aiConsentV2 = true
        if Vault.save(paired) { use(paired) }
    }

    func discardPrevious() {
        Vault.clear()
        pending = nil
    }

    private func use(_ paired: Paired) {
        pending = nil
        mac = Mac(PairingLink.address(of: paired.host), token: paired.token, ticket: paired.ticket, key: paired.key)
        controls = mac.map { Controls($0, owner: askForOwner) }
        ui = Ui(macName: paired.name)
    }

    /// Returns what went wrong, or nil.
    func pair(_ link: PairingLink) async -> String? {
        do {
            let key = link.ticket == nil ? nil : Direct.newKey()
            let pairing = Mac(PairingLink.address(of: link.host), ticket: link.ticket, key: key)
            defer { pairing.hangUp() }
            let (token, name) = try await pairing.pair(code: link.code, name: UIDevice.current.name)
            let paired = Paired(host: pairing.fallbackHost ?? link.host, name: name ?? String(link.host.prefix { $0 != "." }), token: token, aiConsentV2: true, ticket: link.ticket, key: key)
            guard Vault.save(paired) else { return String(localized: "This iPhone couldn’t store the connection safely. Restart it, then use a new code.") }
            leave()
            use(paired)
            return nil
        } catch let no as Refused { return no.message } catch {
            return String(localized: "Your Mac didn’t answer. Check the connection and open Aurafall on your Mac.")
        }
    }

    func unpair() {
        let old = mac
        forget(nil)
        Task {
            do { try await old?.unpair() } catch {
                ui.notice = Notice(text: String(localized: "Removed here, but your Mac didn’t answer. Remove this iPhone in Aurafall’s settings there too."))
            }
        }
    }

    private func forget(_ why: String?) {
        Vault.clear()
        leave()
        (mac, controls) = (nil, nil)
        ui = Ui(notice: why.map { Notice(text: $0) })
    }

    private func leave() {
        checkGreetings = false
        practicingWake = false
        endHandsFree()
        endTraining()
        UserDefaults.standard.removeObject(forKey: "handsFreeConsent")
        UserDefaults.standard.removeObject(forKey: "trained")   // the next Mac doesn't know the voice
        notifying?.cancel()
        notifying = nil
        alerts = []
        sound.quiet = nil
        mac?.hangUp()
        for task in [following, talking, outgoing, speaking] { task?.cancel() }
        following = nil
        link.reset()
        patienceTimer?.cancel()
        narrator = Narrator()
        lastReply = nil
        isAloud = false
    }

    // MARK: Connection

    private var changes = 0
    private var pauses: [UUID: Task<Void, any Error>] = [:]

    /// The network has changed, so it's worth trying again at once.
    private func hurry() {
        changes += 1
        pauses.values.forEach { $0.cancel() }
    }

    /// Waits before the next try, but not if anything has changed since the last one.
    func pauser() -> (TimeInterval) async -> Void {
        var seen = changes
        return { [self] time in
            if seen == changes {
                let id = UUID(), pause = Task { try await Task.sleep(for: .seconds(time)) }
                pauses[id] = pause
                await withTaskCancellationHandler { _ = await pause.result } onCancel: { pause.cancel() }
                pauses[id] = nil
            }
            seen = changes
        }
    }

    /// Restart the event reader only. Closing every socket here used to
    /// interrupt uploads, speech playback and screen viewing too.
    private func checkConnection(returned: Bool = false) {
        if !ui.isConnected { hurry() }
        guard following != nil, link.needsRefresh(at: uptime(), silence: Mac.silence, returned: returned) else { return }
        following?.cancel()
        following = nil
        link.reset()
        ui.isConnected = false
        connect()
        hurry()
    }

    private func connect() {
        guard following == nil, let mac else { return }
        let generation = link.generation
        following = Task { await follow(mac, generation: generation) }
    }

    private func follow(_ mac: Mac, generation: UInt64) async {
        let pause = pauser()
        func current() -> Bool {
            !Task.isCancelled && self.mac === mac && link.generation == generation
        }
        while current() {
            link.beganAttempt(at: uptime())
            var isClosed = false
            do {
                try await mac.events { [self] in
                    guard current() else { return }
                    link.received(at: uptime())
                } show: { [self] in
                    guard current() else { return }
                    show($0)
                }
            } catch let no as Refused {
                guard current() else { return }
                if no.status == 401 { return forgetRemoved() }
                ui.notice = Notice(text: no.message)
            } catch { isClosed = error is NotReady }
            guard current() else { return }
            update {
                $0.isConnected = false
                $0.isMacReady = !isClosed
            }
            let active = ui.isBusy || ui.inConversation
            await pause(link.retry(active: active))
        }
    }

    func forgetRemoved() { forget(String(localized: "This iPhone was removed on your Mac. Connect it again to use it.")) }

    private func show(_ new: MacState) {
        let isExpected = narrator.isWaiting
        let line = narrator.next(new)
        lastReply = line ?? lastReply
        if let id = new.speech, lastReply?.speech == id, let text = new.reply, new.confirm == nil { lastReply?.text = text }
        update {
            $0.state = new
            $0.isConnected = true
            $0.canRepeat = lastReply != nil && lastReply?.text == new.reply && new.confirm == nil
        }
        if ui.handsFree && new.isWorking { lastInteraction = uptime() }
        sound.quiet = new.quiet
        let manner = isExpected && isAloud && !hasSlept ? Sound.Manner.aloud : .discreet
        if let line, !(new.isUnasked && sound.isQuiet), isExpected || sound.mayInterrupt { speak(line, manner) }
        if let remark = narrator.meanwhile(new) { speak(remark, manner) }
        waitForReply()
        deliverAlerts()
    }

    private func waitForReply() {
        ui.isWaiting = narrator.isWaiting
        patienceTimer?.cancel()
        if narrator.isWaiting {
            patienceTimer = Task {
                try await Task.sleep(for: .seconds(Self.patience))
                ui.isWaiting = false
            }
        }
    }

    // MARK: Talking

    /// False without the microphone. Once the user has answered whether it's allowed, `retry` runs.
    private func mayRecord(else retry: @escaping () -> Void) -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: ui.notice = Notice(text: String(localized: "To talk to your Mac, allow the microphone in Settings."), needsSettings: true)
        default:
            Task {
                await AVAudioApplication.requestRecordPermission()
                retry()
            }
        }
        return false
    }

    /// Not while the Mac may still ask something: the page would hide a question that goes ahead without a no.
    var canTrain: Bool { !practicingWake && training == nil && !ui.isSending && !ui.isWaiting && ui.state?.confirm == nil && (ui.handsFree || !ui.isBusy) }

    /// Opens the page that teaches the Mac the voice.
    func train() {
        guard let mac, canTrain, mayRecord(else: train) else { return }
        endHandsFree()
        hush()
        training = Training(mac, trained: saved("trained"), keep: { save($0, as: "trained") }, owner: askForOwner) { [self] in
            await talking?.value
            await speaking?.value
            (sound.isFinished, sound.isHeld) = (false, false)
            defer { level = 0 }
            return try await sound.record(withNotes: false, live: nil) { level = min($0 / 4_000, 1) }
        }
    }

    func endTraining() {
        training?.stop()
        training = nil
    }

    /// In a conversation the microphone is on without the button, except while the iPhone sends or speaks.
    var isConversing: Bool { ui.inConversation && !ui.isListening && !ui.isSending && !ui.isSpeaking }

    /// Starts listening, and ends early if it already does. In a conversation it sends what is being said, or else ends the conversation.
    func press() {
        guard !practicingWake else { return }
        checkingName?.cancel()
        checkingName = nil
        if pausedForCall { endHandsFree() }
        if ui.isListening { return sound.isFinished = true }
        if isConversing {
            if sound.isMidSentence { sound.isFinished = true } else { awaitName() }
            return
        }
        guard let mac, training == nil, uptime() - talkingEnded >= Self.samePress else { return }   // meant to end the recording that just ended
        guard mayRecord(else: press) else { return }
        hasSlept = false
        backgroundExpired = false
        hush()
        let isLookedAt = UIApplication.shared.applicationState == .active
        let confirm = ui.state?.confirm   // what a yes is about, even if the Mac has moved on by the end of it
        sound.isFinished = false
        isAloud = true
        update {
            $0.isListening = true
            $0.notice = nil
        }
        if let activity = ui.activity { island.appear(activity) }
        checkConnection()
        let live = LiveAudio(mac: mac, lang: requestLanguage)
        talking?.cancel()   // hands-free listens again afterwards
        talking = Task { [speaking, before = talking] in
            defer { live.cancel() }
            await before?.value   // or it would switch the microphone off in the middle of this
            await speaking?.value
            do {
                let samples = try await sound.record(withNotes: !isLookedAt, live: live) { loudness in
                    level = min(loudness / 4_000, 1)
                    if !ui.isHearing { ui.isHearing = true }
                }
                if let samples {
                    var request = live.finish(samples, confirm: confirm)
                    // Anyone can press Talk on a locked phone, and only an open app is a sure sign that it's unlocked.
                    request.locked = !isLookedAt || UIApplication.shared.applicationState != .active
                    send(request)
                    if ui.handsFree { (ui.inConversation, lastInteraction) = (true, uptime()) }   // it was called, only with a finger
                } else { tell(String(localized: "I didn’t hear anything.")) }
            } catch {
                if !(error is CancellationError) { ui.notice = Notice(text: String(localized: "Something else is using the sound right now.")) }
            }
            talkingEnded = uptime()
            level = 0
            update {   // only now, as something always has to go on or iOS stops the app
                $0.isListening = false
                $0.isHearing = false
            }
        }
    }

    func micOffFromIsland() {
        guard ui.handsFree || pausedForCall else { return }
        if ui.isListening { talking?.cancel() }
        endHandsFree()
    }

    func finishFromIsland() {
        guard ui.isListening || isConversing else { return }
        press()
    }

    /// The same from Control Center, the Lock Screen, the Action button or Siri. False if that takes the app to be open.
    func pressOutside() async -> Bool {
        let isOpen = UIApplication.shared.applicationState != .background
        guard isOpen || mac != nil && AVAudioApplication.shared.recordPermission == .granted && island.isAllowed else { return false }
        if !isOpen && !ui.isListening && !ui.handsFree {
            guard !practicingWake, training == nil, uptime() - talkingEnded >= Self.samePress else { return true }
            guard island.appear(.init(step: .listening, status: String(localized: "Listening"))) else { return false }
        }
        // Answer from the Island means record an answer. In an idle conversation
        // the ordinary Talk toggle would otherwise send the phone to standby.
        if isConversing && ui.activity?.step == .asking && !sound.isMidSentence { awaitName() }
        press()
        while !Task.isCancelled && ui.isListening && !ui.isHearing { try? await Task.sleep(for: .milliseconds(50)) }   // by then iOS knows why the app has to go on
        return true
    }

    /// The big button goes down: talking starts at once, whether it is held or only tapped. True if it did.
    func touch() -> Bool {
        if ui.isListening { return false }
        if isConversing {   // only letting go tells what it was
            sound.isHeld = true
            return false
        }
        press()
        sound.isHeld = ui.isListening
        return ui.isListening
    }

    /// And up again. After a tap it goes on listening until the user has finished; held, or tapped the second time, it sends.
    func letGo(hasStarted: Bool, wasHeld: Bool) {
        sound.isHeld = false
        if isConversing && !wasHeld { return press() }
        guard wasHeld ? ui.isListening || ui.inConversation : ui.isListening && !hasStarted else { return }
        Task {
            if wasHeld { try? await Task.sleep(for: Self.tail) }   // people let go while they say the last word
            sound.isFinished = true
        }
    }

    func type(_ text: String) {
        guard let confirm = ui.state?.confirm else { return send(Request(typed: text, lang: requestLanguage)) }
        guard let approve = yesOrNo(text) else { return ui.notice = Notice(text: String(localized: "Answer yes or no first.")) }
        decide(confirm, approve)
    }

    func sendAgain(_ request: Request) {
        if request.timeLeft() > 0 { send(request) } else { ui.notice = Notice(text: String(localized: "That was too long ago to send again. Please ask once more.")) }
    }

    private func send(_ request: Request) {
        var request = request
        // A countdown makes no sound, so only for someone who can see it and say no.
        // shortcut: it still goes on if the app is closed after sending, until the phone can tell the Mac that it was closed.
        request.seesCountdown = !request.locked && !UIAccessibility.isVoiceOverRunning
        isAloud = request.isSpoken
        hasSlept = false
        if !isAloud { sound.isPrivate = false }
        ui.notice = nil
        reach { [self] in
            if request.confirm == nil || !narrator.isWaiting { narrator.sent() }
            let answer = try await answered(within: request.timeLeft()) { try await $0.say(request, within: $1) }
            diary.note(.sent, answer?.status ?? "no answer")
            guard let answer else {
                narrator.giveUp()
                if request.confirm != nil { return tell(String(localized: "I couldn’t tell whether your answer arrived. Look at your Mac.")) }
                return tell(macProblem ?? String(localized: "That didn’t reach your Mac."), aloud: isAloud, unsent: request)
            }
            switch answer.status {
            case "locked":
                if request.confirm == nil { narrator.giveUp() }
                tell(String(localized: "Open the app to say yes."), aloud: !request.handsFree)
            case "stopped":
                narrator.giveUp()
                tell(String(localized: "Stopped."), aloud: isAloud)
            case "nothing", "notYou":
                if request.confirm == nil { narrator.giveUp() }
                tell(answer.status == "notYou" ? String(localized: "That didn’t sound like you, so I left it.") : String(localized: "I didn’t catch that."), aloud: isAloud)
                if request.confirm != nil { askAgain(aloud: isAloud) }
            case "mac":
                ui.inConversation = false
                if request.confirm == nil { narrator.giveUp() }
                ui.notice = Notice(text: String(localized: "Your Mac heard this too, so it answers."))
            case "quiet":   // "wait" over a reply: it has stopped, and that was all
                if request.confirm == nil { narrator.giveUp() }
            default:
                if answer.status == "accepted" { acceptedCount += 1 }
                if request.locked && request.confirm != nil { return }
                if let confirm = request.confirm { try await settle(confirm, answer.heard) } else if let line = narrator.accepted(answer.heard) { speak(line, isAloud ? .aloud : .discreet) }
            }
        }
    }

    /// Does what a spoken answer means, unless the Mac understood it itself and has already moved on.
    private func settle(_ confirm: Confirm, _ heard: String?) async throws {
        if let approve = yesOrNo(heard) { return try await self.confirm(confirm, approve, isOnlyAnswer: false) }
        let end = uptime() + Self.settling
        while uptime() < end {
            if ui.state?.confirm?.id != confirm.id { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        askAgain()
    }

    /// Asks what is waiting now, as the next yes counts for that, even if it was something else when they began to talk.
    private func askAgain(aloud: Bool = true) {
        guard let state = ui.state, let confirm = state.confirm else { return }
        let lang = state.lang, question = Narrator.ask(confirm, lang)
        ui.notice = Notice(text: [ui.notice?.text, question].compactMap(\.self).joined(separator: "\n"))
        if aloud && confirm.secondsLeft == nil { speak(Line(text: question, lang: lang), .aloud) }
    }

    func decide(_ confirm: Confirm, _ approve: Bool) {
        hush()
        ui.notice = nil
        reach { [self] in try await self.confirm(confirm, approve, isOnlyAnswer: true) }
    }

    private func confirm(_ confirm: Confirm, _ approve: Bool, isOnlyAnswer: Bool) async throws {
        var tries = 0
        do {
            let done: Void? = try await answered(within: Self.confirmLimit) {
                tries += 1
                try await $0.confirm(confirm.id, approve, within: $1)
            }
            if done == nil { tell(String(localized: "I couldn’t tell whether your answer arrived. Look at your Mac.")) }
        } catch let no as Refused where no.status == 409 {
            if isOnlyAnswer && tries == 1 { tell(String(localized: "That was no longer waiting for an answer.")) }   // otherwise an earlier one got through
        }
    }

    func stop() {
        endHandsFree()
        talking?.cancel()
        hush()
        narrator.giveUp()
        reach { [self] in
            let done: Void? = try await answered(within: Self.stopLimit) { try await $0.stop(within: $1) }
            if done == nil { tell(String(localized: "Stop didn’t reach your Mac.")) }
        }
    }

    /// The same from the Lock Screen, where the app may go on only until this returns.
    func stopOutside() async {
        stop()
        await outgoing?.value
    }

    /// One thing at a time goes to the Mac, and the newest wins: whoever repeats themselves doesn't want it done twice.
    private func reach(_ work: @escaping () async throws -> Void) {
        outgoing?.cancel()
        if !ui.isConnected { hurry() }
        ui.isSending = true
        outgoing = Task {
            do { try await work() } catch let no as Refused {
                if no.status == 401 { return forgetRemoved() }
                narrator.giveUp()
                tell(no.message)
            } catch {}   // cancelled: something newer goes to the Mac
            if Task.isCancelled { return }
            waitForReply()
            update {
                $0.isSending = false
                $0.isRetrying = false
            }
            deliverAlerts()
        }
    }

    private func answered<T>(within limit: TimeInterval, _ attempt: (Mac, TimeInterval) async throws -> T) async throws -> T? {
        var isAgain = false
        macProblem = nil
        return try await untilAnswered(within: limit, pause: pauser()) { left in
            update {
                $0.isRetrying = isAgain
                $0.isMacReady = macProblem == nil
            }
            isAgain = true
            guard let mac else { throw CancellationError() }
            do {
                let answer = try await attempt(mac, left)
                if !ui.isConnected { hurry() }   // it's back, so follow it again at once
                return answer
            } catch {
                macProblem = (error as? NotReady).map { $0.why ?? String(localized: "Aurafall isn’t open on your Mac.") }
                throw error
            }
        }
    }

    // MARK: Speaking

    private func tell(_ text: String, aloud: Bool = true, unsent: Request? = nil) {
        ui.notice = Notice(text: text, unsent: unsent)
        if aloud { speak(Line(text: text, lang: .written(text)), isAloud ? .aloud : .discreet) }
    }

    /// Says the last reply once more, from the start.
    func playAgain() {
        hush()
        sound.isPrivate = false
        if let lastReply { speak(lastReply, .aloud) }
    }

    private func hush() { speaking?.cancel() }

    private func loseSound(toOther: Bool) {
        if toOther {
            recovery.interrupt(listening: ui.handsFree)
            if recovery.pending { diary.note(.blocked) }
        } else { recovery = .idle }
        stopListening()
        training?.interrupt()
        if ui.isListening {
            talking?.cancel()
            ui.notice = Notice(text: String(localized: "Something else is using the sound right now."))
        }
        hush()
    }

    private func speak(_ line: Line, _ manner: Sound.Manner) {
        if training != nil || practicingWake { return }   // the Mac would learn that voice; the line can still be read
        if ui.handsFree && !ui.isListening && !sound.isHeld && !sound.isTalkedOver { talking?.cancel() }   // what is said with the button or over a reply comes first
        lines += 1
        speaking = Task { [previous = speaking] in
            defer { ui.saying = nil; lines -= 1; lastInteraction = uptime(); deliverAlerts() }
            await withTaskCancellationHandler { await previous?.value } onCancel: { previous?.cancel() }
            while sound.isTalkedOver && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }   // until that is recorded
            if Task.isCancelled { return }   // whoever cancelled it may be waiting for this to end
            await talking?.value
            if let id = line.speech, let mac {
                let over = ui.inConversation && manner == .aloud ? interruption(of: id, mac) : nil
                if (try? await sound.stream(id, from: mac, lang: line.lang, manner: manner, over: over, begins: { self.begins(line, $0) })) == true { return }
            }
            if Task.isCancelled { return }
            let recording = await recording(line.speech)
            try? await sound.say(line.text, recording, in: line.lang, manner, begins: { self.begins(line, $0) })   // if the sound belongs to a call, it can still be read
        }
    }

    /// Only during a conversation, because anybody in the room may talk outside one. The Mac knows whether that was only the reply itself, or a voice it shouldn't listen to.
    private func interruption(of id: String, _ mac: Mac) -> Sound.Over {
        ({ [self] in ui.inConversation }, { [self] words, isSure in
            let isTheirs = (try? await mac.overheard(words, over: id, lang: requestLanguage, isSure: isSure)) == true
            if !Task.isCancelled { diary.note(isTheirs ? .over : .notOver) }
            return isTheirs
        }, hush)
    }

    /// The line can be heard, or a sentence of it. Marks that never played are reported when the sound stops, so they must not count for the next line.
    private func begins(_ line: Line, _ sentence: String?) {
        if let sentence { if ui.saying?.speech == line.speech { ui.saying?.begin(sentence) } } else if ui.saying == nil { ui.saying = Saying(text: line.text, speech: line.speech) }
    }

    /// Nil if the phone has to say it itself.
    private func recording(_ id: String?) async -> Data? {
        guard let id, let mac else { return nil }
        return try? await untilAnswered(within: Self.speechLimit, pause: pauser()) { _ in try await mac.speech(id) }
    }
}

extension Phone {
    /// Start only from an authenticated user action, after the in-app disclosure.
    func startOutside() async -> Bool {
        if ui.handsFree { return true }
        guard mac != nil, !practicingWake, !pausedForCall, training == nil, !ui.isBusy, island.isAllowed,
              UserDefaults.standard.bool(forKey: "handsFreeConsent"),
              AVAudioApplication.shared.recordPermission == .granted, WakePhrase.isAuthorized else { return false }
        startHandsFree()
        // An audio intent must stay alive until the Live Activity and microphone are both running.
        let deadline = uptime() + 6
        while !microphoneReady && listeningLoop != nil && !Task.isCancelled && uptime() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if microphoneReady { return true }
        endHandsFree()
        return false
    }

    private func tryResuming() {
        guard mac != nil, !practicingWake, training == nil, listeningLoop == nil,
              recovery.beginIfReady(busy: ui.isBusy) else { return }
        startHandsFree(resuming: true)
    }

    func startHandsFree(resuming: Bool = false) {
        guard listeningLoop == nil, !practicingWake, training == nil, !ui.isBusy, let mac else { return }
        if !resuming { recovery = .idle }
        checkConnection()
        listeningLoop = Task {
            if resuming {
                // Wait for the cancelled turn to release the previous microphone.
                await talking?.value
                guard !Task.isCancelled else { return }
                guard AVAudioApplication.shared.recordPermission == .granted, WakePhrase.isAuthorized else {
                    return unavailable()
                }
            } else if !(await AVAudioApplication.requestRecordPermission()) {
                if !Task.isCancelled { unavailable() }
                return
            } else if !(await WakePhrase.authorize()) {
                if !Task.isCancelled { unavailable() }
                return
            }
            guard !Task.isCancelled, self.mac === mac else { return }
            if resuming && ui.isBusy {
                listeningLoop = nil
                recovery = .ready
                return
            }
            var starting = ui
            starting.handsFree = true
            starting.pausedForCall = false
            starting.inConversation = false
            guard let activity = starting.activity, island.appear(activity) else {
                endHandsFree()
                ui.notice = Notice(text: String(localized: "Allow Live Activities for Jarvis in Settings, then start Hands-Free again."), needsSettings: true)
                return
            }
            UserDefaults.standard.set(true, forKey: "handsFreeConsent")
            hasSlept = false
            update { $0.handsFree = true; $0.pausedForCall = false; $0.inConversation = false }
            sound.caller = 0
            if !resuming { tally = Tally(); diary.note(.on) }
            while !Task.isCancelled {
                if ui.isSpeaking && (sound.isInUse || !sound.isTalkedOver) || ui.isSending || ui.isListening {   // a new line waits for what was said over the last one
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                if ui.state?.isWorking == true || ui.isWaiting { lastInteraction = uptime() }
                if uptime() - lastInteraction >= 120 { ui.inConversation = false }
                let turn = Task { await handsFreeTurn(mac) }, began = uptime()
                talking = turn
                await turn.value
                if !Task.isCancelled {
                    tally.seconds += uptime() - began
                    island.refreshIfNeeded(ui.activity)
                }
            }
        }
    }

    private func unavailable(_ why: Diary.Kind = .deaf) {
        if ui.handsFree { diary.note(why) }
        endHandsFree()
        ui.notice = why == .busy ? Notice(text: String(localized: "Something else is using the sound right now."))
            : Notice(text: String(localized: "Hands-free needs microphone access and on-device English speech recognition."), needsSettings: true)
    }

    /// Ends the conversation.
    private func awaitName() {
        ui.inConversation = false
        if !ui.isListening { talking?.cancel() }
    }

    /// This iPhone answers to its name at once. The Mac only hears about it, so that it stays quiet. An older one may answer itself, and then it has the conversation.
    private func answerToName(_ mac: Mac) {
        tally.greetings += 1
        diary.note(.heard, "Hi Jarvis")
        Task {
            guard let isTaken = try? await mac.called() else {
                tally.unanswered += 1
                return diary.note(.sent, "no answer")
            }
            guard isTaken else { return }
            diary.note(.mac)
            hush()
            awaitName()
        }
    }

    func endHandsFree() {
        recovery = .idle
        stopListening()
    }

    private func stopListening() {
        checkingName?.cancel()
        checkingName = nil
        listeningLoop?.cancel()
        listeningLoop = nil
        microphoneReady = false
        guard ui.handsFree else { ui.pausedForCall = recovery.pending; return }
        if !recovery.pending { diary.note(.off) }
        if !ui.isListening { talking?.cancel() }
        sound.closeEar()
        level = 0
        update { $0.handsFree = false; $0.inConversation = false; $0.pausedForCall = recovery.pending }
    }

    private func handsFreeTurn(_ mac: Mac) async {
        let active = ui.inConversation, confirm = ui.state?.confirm
        let live = LiveAudio(mac: mac, lang: requestLanguage)
        defer { live.cancel(); level = 0 }
        do {
            try Task.checkCancellation()
            let wake = try WakePhrase()
            defer { wake.cancel() }
            var isAnswering = false
            wake.onName = { [self] in   // not only after the pause, or the Mac would have begun to answer
                guard !isAnswering, sound.isMidSentence else { return }   // too quiet to be a request here, so the Mac may be closer
                isAnswering = true
                answerToName(mac)
            }
            sound.isFinished = false
            sound.isHeld = false
            let samples = try await sound.record(withNotes: false, live: active ? live : nil, wake: wake) { volume in
                if ui.handsFree && !Task.isCancelled { microphoneReady = true }
                if case .starting = recovery, !Task.isCancelled {
                    recovery = .idle
                    diary.note(.resumed)
                }
                if active { level = min(volume / 4000, 1) }
            }
            let began = uptime() - Double(samples?.count ?? 0) / Double(sampleRate)   // maybe while a reply was still being read
            try Task.checkCancellation()
            if samples != nil { await wake.finish() }
            try Task.checkCancellation()
            if wake.failed { return unavailable() }
            guard let samples else { return }
            var greeting = Greeting(wake.words)
            if active, greeting == .other, Greeting.plausible(wake.words, goodbye: true),
               personalWake?.matches(Array(samples.suffix(3 * sampleRate)), goodbye: true) == true {
                greeting = .bye
            }
            if !active, greeting == .other {
                let plausible = Greeting.plausible(wake.words)
                let clip = Array(samples.suffix(3 * sampleRate))
                let learned = personalWake?.matches(clip) == true
                if plausible && learned {
                    greeting = .hello
                } else if checkGreetings && (plausible || learned) {
                    verifyWhileListening(clip, on: mac)
                    return
                }
            }
            if greeting != .other { checkingName?.cancel(); checkingName = nil }
            if greeting == .bye { diary.note(.heard, "Bye Jarvis"); (ui.inConversation, sound.isOverUntil) = (false, uptime() + 20); return }
            guard active || greeting != .other else { return }
            lastInteraction = uptime()
            ui.inConversation = true
            if greeting != .other {
                sound.caller = voiceLevel(samples)
                wake.onName()
            }
            if greeting == .hello {
                isAloud = true
                let reply = String(localized: "Yes?")
                return speak(Line(text: reply, lang: .written(reply)), .aloud)
            }
            var request = live.finish(samples, confirm: confirm)
            request.handsFree = true
            request.locked = began < activeSince || UIApplication.shared.applicationState != .active
            if greeting == .continuation { request.nameEnds = wake.end }
            send(request)
        } catch {
            guard !Task.isCancelled else { return }
            if error is SoundBusy, let delay = recovery.retryDelay() {
                try? await Task.sleep(for: delay)
                return
            }
            unavailable(error is SoundBusy ? .busy : .deaf)
        }
    }

    /// Keep listening while the Mac checks a possible greeting. A delayed answer
    /// cannot interrupt a new conversation, change Macs, or send a request.
    private func verifyWhileListening(_ clip: [Int16], on mac: Mac) {
        guard checkingName == nil else { return }
        diary.note(.nearly)
        checkingName = Task {
            defer { if !Task.isCancelled { checkingName = nil } }
            guard !Task.isCancelled, (try? await mac.verifyGreeting(clip)) == true,
                  !Task.isCancelled, self.mac === mac, checkGreetings, ui.handsFree,
                  !ui.inConversation, !ui.isBusy, !sound.isMidSentence else { return }
            sound.caller = voiceLevel(clip)
            tally.greetings += 1
            lastInteraction = uptime()
            ui.inConversation = true
            isAloud = true
            let reply = String(localized: "Yes?")
            speak(Line(text: reply, lang: .written(reply)), .aloud)
        }
    }

    func beginWakePractice() {
        guard canTrain, !ui.isBusy else { return }
        endHandsFree()
        practicingWake = true
    }

    func endWakePractice() { practicingWake = false }

    func recordExample() async throws -> PersonalWake.Shape? {
        guard practicingWake, await AVAudioApplication.requestRecordPermission() else { throw SoundBusy() }
        await talking?.value
        try Task.checkCancellation()
        guard practicingWake, UIApplication.shared.applicationState == .active else { return nil }
        sound.isFinished = false
        sound.isHeld = false
        let clip = try await sound.record(withNotes: false, live: nil) { _ in }
        try Task.checkCancellation()
        return clip.flatMap(PersonalWake.shape)
    }

    func setPersonalWake(_ profile: PersonalWake?) throws {
        if let profile {
            try JSONEncoder().encode(profile).write(to: PersonalWake.file, options: [.atomic, .completeFileProtection])
        } else if FileManager.default.fileExists(atPath: PersonalWake.file.path) {
            try FileManager.default.removeItem(at: PersonalWake.file)
        }
        personalWake = profile
    }

    func enableNotifications() {
        Task {
            let isAllowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) == true
            ui.notice = isAllowed ? Notice(text: String(localized: "Completion alerts are on."))
                : Notice(text: String(localized: "To get alerts, allow notifications in Settings."), needsSettings: true)
            deliverAlerts()
        }
    }

    func clearAlerts() { alerts = [] }

    private func deliverAlerts() {
        guard notifying == nil, !ui.isBusy, ui.isConnected, let state = ui.state,
              state.agentAlertsReady, !state.isWorking, !state.agentAlerts.isEmpty, let mac else { return }
        notifying = Task {
            defer { if !Task.isCancelled { notifying = nil } }
            await deliver(state.agentAlerts, from: mac)
        }
    }

    private func deliver(_ waiting: [CompletionAlert], from mac: Mac) async {
        for alert in waiting {
            guard !Task.isCancelled, self.mac === mac else { return }
            if !alerts.contains(where: { $0.id == alert.id }) {
                if UIApplication.shared.applicationState != .active { guard await notify(alert) else { return } }
                guard !Task.isCancelled else { return }
                alerts = Array((alerts + [alert]).suffix(24))
                if UIApplication.shared.applicationState == .active && sound.mayInterrupt { speak(Line(text: alert.text, lang: alert.lang), .discreet) }
            }
            do { try await mac.acknowledge(alert.id) } catch { return }
        }
    }

    /// The look itself. iOS allows half a minute for it.
    func refresh() async {
        readVault()
        await planRefresh()
        guard !isInFront, !ui.isBusy, !ui.handsFree, notifying == nil, let mac else { return }
        checkConnection()
        let look = Task { await deliver(mac.news(), from: mac) }
        notifying = look
        let limit = Task { try await Task.sleep(for: .seconds(20)); look.cancel() }
        await withTaskCancellationHandler { await look.value } onCancel: { look.cancel() }
        limit.cancel()
        if notifying == look { notifying = nil }
        deliverAlerts()   // the app may have been opened meanwhile
    }
}
