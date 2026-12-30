import AVFAudio
import BackgroundTasks
import Network
import UserNotifications
import UIKit

/// What the view of the Mac's screen has to show.
nonisolated enum Watched {
    case picture(Data)
    case video(UIImage)
    case trouble(String)
    case over(String)
}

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
    private var listeningLoop: Task<Void, Never>?
    private var lastInteraction = uptime()
    private(set) var alerts: [CompletionAlert] = saved("alerts") ?? [] { didSet { save(alerts, as: "alerts") } }
    private(set) var tally: Tally = saved("tally") ?? Tally() { didSet { save(tally, as: "tally") } }
    /// Not nil while the page that teaches the Mac the voice is open. Then nothing else uses the microphone or talks.
    private(set) var training: Training?
    private(set) var controls: Controls?
    private var notifying: Task<Void, Never>?
    private(set) var acceptedCount = 0

    /// Whether the app is open.
    var isInFront = false {
        didSet {
            if isInFront && !oldValue { readVault(); checkConnection(); deliverAlerts() }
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

    private let sound = Sound()
    private let island = Island()
    private var narrator = Narrator()
    private var mac: Mac?
    private var following: Task<Void, Never>?
    private var talking: Task<Void, Never>?
    private var talkingEnded: TimeInterval = 0
    private var outgoing: Task<Void, Never>?
    private var speaking: Task<Void, Never>?
    private var lines = 0 { didSet { ui.isSpeaking = lines > 0 } }
    private var patienceTimer: Task<Void, any Error>?
    private var lease = UIBackgroundTaskIdentifier.invalid
    private var lastSign: TimeInterval = 0
    private var lastReply: Line?
    /// The last request was spoken, so the reply is too, wherever the phone is.
    private var isAloud = false
    /// iOS stopped the app since then. Whoever opens it later may not expect to hear anything, so the reply keeps to the silent switch.
    private var hasSlept = false
    /// Why the Mac couldn't answer the last try, if it said so.
    private var macProblem: String?

    private init() {
        readVault()
        sound.onLoss = { [weak self] in self?.loseSound() }
        Task { for await _ in NWPathMonitor() { hurry() } }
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
        keepRunning(ui.isBusy)
        island.show(isAloud || ui.handsFree ? ui.activity : nil)
        if isInFront || ui.isBusy || ui.handsFree { connect() } else if following != nil {
            following?.cancel()
            following = nil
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
        hasSlept = true
        if isAloud, let activity = ui.activity { island.show(activity, isLast: true) }
        Task {
            try? await Task.sleep(for: .seconds(1))   // so that iOS gets to see it
            keepRunning(false)
        }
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
        endHandsFree()
        endTraining()
        UserDefaults.standard.removeObject(forKey: "trained")   // the next Mac doesn't know the voice
        notifying?.cancel()
        notifying = nil
        alerts = []
        sound.quiet = nil
        mac?.hangUp()
        for task in [following, talking, outgoing, speaking] { task?.cancel() }
        following = nil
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
    private func pauser() -> (TimeInterval) async -> Void {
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

    /// While the phone sleeps, connections die unnoticed.
    private func checkConnection() {
        guard uptime() - lastSign > Mac.silence else { return }
        mac?.hangUp()
        hurry()
    }

    private func connect() {
        guard following == nil, let mac else { return }
        following = Task { await follow(mac) }
    }

    private func follow(_ mac: Mac) async {
        let pause = pauser()
        var wait = 1.0
        while !Task.isCancelled {
            var isClosed = false
            do {
                try await mac.events { [self] in lastSign = uptime() } show: { [self] in
                    wait = 1
                    show($0)
                }
            } catch let no as Refused {
                if no.status == 401 { return forgetRemoved() }
                ui.notice = Notice(text: no.message)
            } catch { isClosed = error is NotReady }
            if Task.isCancelled { return }
            update {
                $0.isConnected = false
                $0.isMacReady = !isClosed
            }
            await pause(wait)
            wait = min(wait * 2, 30)
        }
    }

    private func forgetRemoved() { forget(String(localized: "This iPhone was removed on your Mac. Connect it again to use it.")) }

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
    var canTrain: Bool { training == nil && !ui.isSending && !ui.isWaiting && ui.state?.confirm == nil && (ui.handsFree || !ui.isBusy) }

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

    /// Starts listening, and ends early if it already does.
    func press() {
        if ui.handsFree { endHandsFree(); return }
        if ui.isListening { return sound.isFinished = true }
        guard let mac, training == nil, uptime() - talkingEnded >= Self.samePress else { return }   // meant to end the recording that just ended
        guard mayRecord(else: press) else { return }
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
        talking = Task { [speaking] in
            defer { live.cancel() }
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

    /// The same from Control Center, the Lock Screen, the Action button or Siri. False if that takes the app to be open.
    func pressOutside() async -> Bool {
        let isOpen = UIApplication.shared.applicationState != .background
        guard isOpen || mac != nil && AVAudioApplication.shared.recordPermission == .granted && island.isAllowed else { return false }
        press()
        while ui.isListening && !ui.isHearing { try? await Task.sleep(for: .milliseconds(50)) }   // by then iOS knows why the app has to go on
        return true
    }

    /// The big button goes down: talking starts at once, whether it is held or only tapped. True if it did.
    func touch() -> Bool {
        if ui.isListening { return false }
        press()
        sound.isHeld = ui.isListening
        return ui.isListening
    }

    /// And up again. After a tap it goes on listening until the user has finished; held, or tapped the second time, it sends.
    func letGo(hasStarted: Bool, wasHeld: Bool) {
        sound.isHeld = false
        if hasStarted && !wasHeld || !ui.isListening { return }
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
            guard let answer = try await answered(within: request.timeLeft(), { try await $0.say(request, within: $1) }) else {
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
                if request.handsFree { ui.inConversation = false }
                if request.confirm == nil { narrator.giveUp() }
                ui.notice = Notice(text: String(localized: "Your Mac heard this too, so it answers."))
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

    private func loseSound() {
        endHandsFree()
        training?.interrupt()
        if ui.isListening {
            talking?.cancel()
            ui.notice = Notice(text: String(localized: "Something else is using the sound right now."))
        }
        hush()
    }

    private func speak(_ line: Line, _ manner: Sound.Manner) {
        if training != nil { return }   // the Mac would learn that voice; the line can still be read
        if ui.handsFree { talking?.cancel() }
        lines += 1
        speaking = Task { [previous = speaking] in
            defer { lines -= 1; lastInteraction = uptime(); deliverAlerts() }
            await withTaskCancellationHandler { await previous?.value } onCancel: { previous?.cancel() }
            if Task.isCancelled { return }   // whoever cancelled it may be waiting for this to end
            await talking?.value
            if let id = line.speech, let mac, (try? await sound.stream(id, from: mac, lang: line.lang, manner: manner)) == true { return }
            if Task.isCancelled { return }
            let recording = await recording(line.speech)
            try? await sound.say(line.text, recording, in: line.lang, manner)   // if the sound belongs to a call, it can still be read
        }
    }

    /// Nil if the phone has to say it itself.
    private func recording(_ id: String?) async -> Data? {
        guard let id, let mac else { return nil }
        return try? await untilAnswered(within: Self.speechLimit, pause: pauser()) { _ in try await mac.speech(id) }
    }

    // MARK: Watching

    /// Shows the Mac's screen until it's cancelled or over.
    func watch(_ show: @escaping (Watched) -> Void) async {
        let view = UUID().uuidString, pause = pauser()
        if let mac, mac.direct != nil {
            let decoder = ScreenDecoder()
            do {
                let reason = try await mac.film(view) { show(.video(try decoder.decode($0))) }
                if !Task.isCancelled { show(.over(reason)) }
                return
            } catch let no as Refused where no.status != 404 && no.status != 415 {
                return no.status == 401 ? forgetRemoved() : show(.over(no.message))
            } catch { /* Older Macs and unavailable decoders use individual pictures. */ }
        }
        var tag: String?
        while let mac, !Task.isCancelled {
            do {
                guard let picture = try await mac.watch(view, after: tag) else { continue }
                tag = picture.tag
                show(.picture(picture.file))
                if tag == nil { try await Task.sleep(for: .seconds(1)) }
            } catch let no as Refused {
                return no.status == 401 ? forgetRemoved() : show(.over(no.message))
            } catch {
                if Task.isCancelled { return }
                show(.trouble((error as? NotReady).map { $0.why ?? String(localized: "Aurafall isn’t open on your Mac.") } ?? String(localized: "No connection. Trying again")))
                await pause(2)
            }
        }
    }
}

extension Phone {
    func startHandsFree() {
        guard listeningLoop == nil, training == nil, !ui.isBusy, let mac else { return }
        listeningLoop = Task {
            guard await AVAudioApplication.requestRecordPermission(), await WakePhrase.authorize() else {
                if !Task.isCancelled { unavailable() }
                return
            }
            guard !Task.isCancelled, self.mac === mac else { return }
            ui.handsFree = true
            tally = Tally()
            if let activity = ui.activity { island.appear(activity) }
            while !Task.isCancelled {
                if ui.isSpeaking || ui.isSending || ui.isListening {
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                if ui.state?.isWorking == true || ui.isWaiting { lastInteraction = uptime() }
                if uptime() - lastInteraction >= 120 { ui.inConversation = false }
                let turn = Task { await handsFreeTurn(mac) }, began = uptime()
                talking = turn
                await turn.value
                tally.seconds += uptime() - began
            }
        }
    }

    private func unavailable() {
        endHandsFree()
        ui.notice = Notice(text: String(localized: "Hands-free needs microphone access and on-device English speech recognition."), needsSettings: true)
    }

    func endHandsFree() {
        listeningLoop?.cancel()
        listeningLoop = nil
        guard ui.handsFree else { return }
        talking?.cancel()
        level = 0
        update { $0.handsFree = false; $0.inConversation = false }
    }

    private func handsFreeTurn(_ mac: Mac) async {
        let active = ui.inConversation, confirm = ui.state?.confirm
        let background = UIApplication.shared.applicationState != .active
        let live = LiveAudio(mac: mac, lang: requestLanguage)
        defer { live.cancel(); level = 0 }
        do {
            try Task.checkCancellation()
            let wake = try WakePhrase()
            defer { wake.cancel() }
            sound.isFinished = false
            sound.isHeld = false
            let samples = try await sound.record(withNotes: false, live: active ? live : nil, wake: wake) { volume in
                if active { level = min(volume / 4000, 1) }
            }
            try Task.checkCancellation()
            if wake.failed { return unavailable() }
            guard let samples else { return }
            await wake.finish()
            try Task.checkCancellation()
            if wake.failed { return unavailable() }
            let greeting = Greeting(wake.words)
            if greeting == .bye { ui.inConversation = false; return }
            guard active || greeting == .hello || greeting == .continuation else { return }
            lastInteraction = uptime()
            ui.inConversation = true
            var request = live.finish(samples, confirm: confirm)
            request.handsFree = true
            request.locked = background || UIApplication.shared.applicationState != .active
            if greeting == .hello || greeting == .continuation {
                let isTaken = try? await mac.called()   // nil: the Mac didn't answer
                if !Task.isCancelled {
                    tally.greetings += 1
                    if isTaken == nil { tally.unanswered += 1 }
                }
                if isTaken == true { ui.inConversation = false; return }
                try Task.checkCancellation()
                if greeting == .hello {
                    isAloud = true
                    let reply = String(localized: "Yes?")
                    speak(Line(text: reply, lang: .written(reply)), .aloud)
                    return
                }
                request.nameEnds = wake.end
            }
            try Task.checkCancellation()
            request.locked = request.locked || UIApplication.shared.applicationState != .active
            send(request)
        } catch {
            if !Task.isCancelled { unavailable() }
        }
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
                if !isInFront { guard await notify(alert) else { return } }
                guard !Task.isCancelled else { return }
                alerts = Array((alerts + [alert]).suffix(24))
                if isInFront && sound.mayInterrupt { speak(Line(text: alert.text, lang: alert.lang), .discreet) }
            }
            do { try await mac.acknowledge(alert.id) } catch { return }
        }
    }

    private func notify(_ alert: CompletionAlert) async -> Bool {
        let center = UNUserNotificationCenter.current(), content = UNMutableNotificationContent()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return false }
        content.body = alert.text
        do { try await center.add(.init(identifier: alert.id.uuidString, content: content, trigger: nil)) } catch { return false }
        return true
    }

    static let newsTask = (Bundle.main.bundleIdentifier ?? "") + ".news"

    /// Asks iOS to start the closed app for a look at what has finished. iOS decides when, and whether at all.
    private func planRefresh() async {
        guard mac != nil, await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.newsTask)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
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

func saved<T: Decodable>(_ key: String) -> T? { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
func save(_ value: some Encodable, as key: String) { UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key) }
