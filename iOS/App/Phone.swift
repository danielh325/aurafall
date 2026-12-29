import AVFAudio
import Network
import UIKit

/// What the view of the Mac's screen has to show.
nonisolated enum Watched {
    case picture(Data)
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
    /// Whether the app is open.
    var isInFront = false {
        didSet {
            if isInFront && !oldValue { checkConnection() }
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
        if let paired = Vault.load() {
            if paired.aiConsentV2 == true { use(paired) } else { pending = paired }
        }
        sound.onLoss = { [weak self] in self?.loseSound() }
        Task { for await _ in NWPathMonitor() { hurry() } }
    }

    private func update(_ change: (inout Ui) -> Void) {
        var new = ui
        change(&new)
        ui = new
    }

    /// iOS stops an app that isn't open, unless it has a reason to go on.
    private func followUi() {
        keepRunning(ui.isBusy)
        island.show(isAloud ? ui.activity : nil)
        if isInFront || ui.isBusy { connect() } else if following != nil {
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
        mac = Mac(PairingLink.address(of: paired.host), token: paired.token)
        ui = Ui(macName: paired.name)
    }

    /// Returns what went wrong, or nil.
    func pair(_ link: PairingLink) async -> String? {
        do {
            let (token, name) = try await Mac(PairingLink.address(of: link.host)).pair(code: link.code, name: UIDevice.current.name)
            let paired = Paired(host: link.host, name: name ?? String(link.host.prefix { $0 != "." }), token: token, aiConsentV2: true)
            guard Vault.save(paired) else { return String(localized: "This iPhone couldn’t store the connection safely. Restart it, then use a new code.") }
            leave()
            use(paired)
            return nil
        } catch let no as Refused { return no.message } catch {
            return String(localized: "Your Mac didn’t answer. Check that Tailscale is on, here and on the Mac, and that Aurafall is open.")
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
        mac = nil
        ui = Ui(notice: why.map { Notice(text: $0) })
    }

    private func leave() {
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
                try await mac.events { lastSign = uptime() } show: {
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
        update {
            $0.state = new
            $0.isConnected = true
            $0.canRepeat = lastReply != nil && lastReply?.text == new.reply && new.confirm == nil
        }
        if let line, isExpected || !sound.othersPlay { speak(line, isExpected && isAloud && !hasSlept ? .aloud : .discreet) }
        waitForReply()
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

    /// Starts listening, and ends early if it already does.
    func press() {
        if ui.isListening { return sound.isFinished = true }
        if mac == nil || uptime() - talkingEnded < Self.samePress { return }   // meant to end the recording that just ended
        switch AVAudioApplication.shared.recordPermission {
        case .granted: break
        case .denied: return ui.notice = Notice(text: String(localized: "To talk to your Mac, allow the microphone in Settings."), needsMicrophone: true)
        default:
            Task {
                await AVAudioApplication.requestRecordPermission()
                press()
            }
            return
        }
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
        talking = Task { [speaking] in
            await speaking?.value
            do {
                let samples = try await sound.record(withNotes: !isLookedAt) { loudness in
                    level = min(loudness / 4_000, 1)
                    if !ui.isHearing { ui.isHearing = true }
                }
                if let samples { send(Request(spoken: samples, confirm: confirm, lang: language)) } else { tell(String(localized: "I didn’t hear anything.")) }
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
        guard let confirm = ui.state?.confirm else { return send(Request(typed: text, lang: language)) }
        guard let approve = yesOrNo(text) else { return ui.notice = Notice(text: String(localized: "Answer yes or no first.")) }
        decide(confirm, approve)
    }

    func sendAgain(_ request: Request) {
        if request.timeLeft() > 0 { send(request) } else { ui.notice = Notice(text: String(localized: "That was too long ago to send again. Please ask once more.")) }
    }

    private func send(_ request: Request) {
        isAloud = request.isSpoken
        hasSlept = false
        if !isAloud { sound.isPrivate = false }
        ui.notice = nil
        reach { [self] in
            if request.confirm == nil || !narrator.isWaiting { narrator.sent() }
            guard let answer = try await answered(within: request.timeLeft(), { try await $0.say(request, within: $1) }) else {
                narrator.giveUp()
                if request.confirm != nil { return tell(String(localized: "Your answer didn’t reach your Mac, so it counts as no.")) }
                return tell(macProblem ?? String(localized: "That didn’t reach your Mac."), aloud: isAloud, unsent: request)
            }
            switch answer.status {
            case "stopped":
                narrator.giveUp()
                tell(String(localized: "Stopped."), aloud: isAloud)
            case "nothing", "notYou":
                if request.confirm == nil { narrator.giveUp() }
                tell(answer.status == "notYou" ? String(localized: "That didn’t sound like you, so I left it.") : String(localized: "I didn’t catch that."), aloud: isAloud)
                if request.confirm != nil { askAgain(aloud: isAloud) }
            case "mac":   // its own microphone was first, and something else has been asked for since
                if request.confirm == nil { narrator.giveUp() }
                ui.notice = Notice(text: String(localized: "Your Mac heard this too, so it answers."))
            default:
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
        if aloud { speak(Line(text: question, lang: lang), .aloud) }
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
            if done == nil { tell(String(localized: "Your answer didn’t reach your Mac, so it counts as no.")) }
        } catch let no as Refused where no.status == 409 {
            if isOnlyAnswer && tries == 1 { tell(String(localized: "That was no longer waiting for an answer.")) }   // otherwise an earlier one got through
        }
    }

    func stop() {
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
        if ui.isListening {
            talking?.cancel()
            ui.notice = Notice(text: String(localized: "Something else is using the sound right now."))
        }
        hush()
    }

    private func speak(_ line: Line, _ manner: Sound.Manner) {
        lines += 1
        speaking = Task { [previous = speaking] in
            defer { lines -= 1 }
            await withTaskCancellationHandler { await previous?.value } onCancel: { previous?.cancel() }
            if Task.isCancelled { return }   // whoever cancelled it may be waiting for this to end
            await talking?.value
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
    func watch(_ show: (Watched) -> Void) async {
        let view = UUID().uuidString, pause = pauser()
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
