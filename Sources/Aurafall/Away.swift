import Foundation

/// "Stay awake": keeps the Mac and its screen on for a while. Two choices go with it: whether it goes on with the lid closed, and whether the screen goes black
/// at once. With both it is what used to be away mode, for work that goes on from the phone.
///
///     off → here (on, the user is still at the Mac) → gone (black screen, or a closed lid) → locking → off
///
/// `gone` has one way out, whatever the reason: `locking`, which stays black until macOS says the Mac is locked. With neither choice there is no `gone`,
/// and nothing is ever covered or locked.
@MainActor
final class Away: ObservableObject {
    static let shared = Away(.real)
    /// Then whoever speaks at the Mac isn't the user, unless it is surely their voice, and nobody there can call off a countdown. (Tests replace this.)
    static var isUserGone = { ![.off, .here].contains(shared.phase) }

    struct Plan: Equatable {
        /// Nil: until it is turned off.
        var minutes: Int?
        var withLidClosed = false, blackScreen = false
        /// The Mac may be on with nobody there, so it has to be locked when someone comes.
        var isGuarded: Bool { withLidClosed || blackScreen }

        /// What used to be away mode.
        static func away(minutes: Int?) -> Plan { Plan(minutes: minutes, withLidClosed: true, blackScreen: true) }
        @MainActor static var chosen: Plan {
            let settings = AppSettings.shared
            return Plan(minutes: settings.awakeMinutes == 0 ? nil : settings.awakeMinutes, withLidClosed: settings.awakeWithLidClosed, blackScreen: settings.awakeBlackScreen)
        }
    }
    /// What is asked of macOS: nothing, no sleep while the lid is open, or none at all.
    enum Hold: Equatable { case off, lidOpen, always }
    /// How much it has to notice: only what is left to put back, the time as well, or every touch too.
    enum Attention: Equatable { case little, time, touches }
    /// macOS's own scale, which `ProcessInfo.thermalState` blurs: 0 fine, 1 and 2 slowed down, 3 far too hot, 4 about to switch off. The battery is in °C.
    struct Heat: Equatable { var level = 0, battery: Double? = nil }

    enum Phase: Equatable {
        case off
        case here       // input is still normal use
        case gone       // an opened lid or a touch locks
        case locking
        case stuck      // macOS didn't lock: stays black and keeps trying
    }
    enum Event: Equatable { case lid(closed: Bool), touch, power, displays, locked, slept, tick }
    enum Cover { case black, blocking, help }
    struct Ended: Equatable {
        let why: Reason, noticed: Date, at: Date
        var locked = false
    }

    enum Reason: Equatable {
        case turnedOff, opened, closed, touched, locked, slept, lowBattery, tooHot, timeUp, lostHold

        var text: String {
            switch self {
            case .turnedOff: "you turned it off"
            case .opened: "the lid was opened"
            case .closed: "the lid was closed"
            case .touched: "someone touched the Mac"
            case .locked: "the Mac was locked"
            case .slept: "the Mac went to sleep"
            case .lowBattery: "the battery got low"
            case .tooHot: "the Mac got too hot"
            case .timeUp: "the time was up"
            case .lostHold: "macOS stopped letting \(AppName.current) keep the Mac awake"
            }
        }
    }

    /// With a closed lid the heat stays in, and nobody notices it. Being slowed down for this long is enough then; a fanless Mac on its battery gets less time.
    static let hotFor: (battery: TimeInterval, charger: TimeInterval) = (3 * 60, 10 * 60)
    static let hotBattery = 45.0
    /// Closing the lid and changing displays move the pointer a little.
    static let grace: TimeInterval = 3
    /// After a start with a black screen, the user still has to let go of the Mac, or close it.
    static let startGrace: TimeInterval = 10

    @Published private(set) var phase = Phase.off
    @Published private(set) var ended: Ended?
    private(set) var lidClosed = false
    private(set) var usesStandIn = false
    @Published private(set) var until = Date.distantPast   // far in the future without a limit
    @Published private(set) var plan = Plan()
    /// The lock under way, and sending a closed Mac to sleep after it. Both give up after a fixed number of tries.
    private(set) var ending: Task<Void, Never>?, sleeping: Task<Void, Never>?

    private let hw: AwayHardware
    private var settings: AppSettings { .shared }
    private var quietUntil = Date.distantPast
    private var seenBrightness: Float?, owedBrightness: Float?
    private var leaving: (why: Reason, noticed: Date)?
    private var hotSince: Date?

    init(_ hardware: AwayHardware) { hw = hardware }

    var isOn: Bool { phase == .here || phase == .gone }
    /// Nobody may be at the Mac, so it is guarded. Not so if it only stays awake.
    var isAway: Bool { isOn && plan.isGuarded }
    var hasScreen: Bool { hw.hasScreen() }
    var isLidOpen: Bool { !hw.lidClosed() }

    /// Nil without a limit, or while it is off.
    var timeLeft: TimeInterval? { isOn && until != .distantFuture ? max(0, until.timeIntervalSince(hw.now())) : nil }

    // MARK: On and off

    /// While it is on already, this changes it: a new time, or other choices.
    func start(_ wanted: Plan) throws {
        if phase == .gone {   // from the phone, with nobody at the Mac: only the time can change
            until = wanted.minutes.map { hw.now().addingTimeInterval(Double($0) * 60) } ?? .distantFuture
            plan.minutes = wanted.minutes
            return
        }
        guard phase == .off || phase == .here else { throw ToolError.failed("The Mac is being locked. Sign in, then try again.") }
        if wanted.isGuarded {
            if hw.isLocked() { throw ToolError.failed("Your Mac is locked, so \(AppName.current) can't use your apps. Sign in on it first, then try again.") }
            if let problem = hw.cannotLock() { throw ToolError.failed(problem) }
        }
        let before = (plan, until, phase)
        (plan, until, hotSince) = (wanted, wanted.minutes.map { hw.now().addingTimeInterval(Double($0) * 60) } ?? .distantFuture, nil)
        let problem: String? = switch limit() {
        case .lowBattery: "The battery is too low to stay awake. Plug in the charger first."
        case .some: "The Mac is too hot to stay awake. Let it cool down first."
        case nil: nil
        }
        if let problem {
            if before.2 == .here { (plan, until) = (before.0, before.1) }
            throw ToolError.failed(problem)
        }
        // The watchdog comes first, so from here on a crash can't leave the Mac awake. Without the lid switch or a black screen there is nothing to clean up.
        if !hw.watchdog(wanted.isGuarded ? .here : nil) { return try giveUp("Couldn't start the helper that keeps this safe.") }
        if let problem = listen(wanted.blackScreen || wanted.withLidClosed ? .touches : .time) { return try giveUp(problem) }
        if !hold() { return try giveUp("macOS didn't let \(AppName.current) keep the Mac awake.") }
        sleeping?.cancel()
        (lidClosed, usesStandIn, ended) = (hw.lidClosed(), false, nil)
        seenBrightness = owedBrightness ?? hw.brightness()
        phase = .here
        if plan.blackScreen { leave(quiet: Self.startGrace) } else if lidClosed, !hw.docked(), plan.withLidClosed { leave() }
    }

    func extend(minutes: Int) { if isOn, until != .distantFuture { until += Double(minutes) * 60 } }

    private func hold() -> Bool { hw.hold(plan.withLidClosed ? .always : .lidOpen) }

    func end() { if isOn { finish(.turnedOff) } }

    /// The user has gone: the screen goes black, and from now on an opened lid or a touch locks the Mac.
    func leave(quiet: TimeInterval = Away.grace) {
        guard phase == .here, plan.isGuarded else { return }
        phase = .gone
        hw.handOver()
        quietUntil = hw.now().addingTimeInterval(quiet)
        cover(.black)
        guard hw.watchdog(.gone(owedBrightness)) else { return finish(.lostHold) }
        addScreenIfNeeded()
    }

    /// After a crash that took the watchdog with it, a closed lid could still leave the Mac awake.
    func recover() { if phase == .off { putBack() } }

    private func giveUp(_ why: String) throws {
        phase = .off
        putBack()
        throw ToolError.failed(why)
    }

    private func listen(_ attention: Attention) -> String? { hw.listen(attention) { [weak self] in self?.handle($0) } }

    // MARK: What happens meanwhile

    func handle(_ event: Event) {
        switch phase {
        case .off: if isPutBack() { hw.stopListening() }; return
        case .locking, .stuck: return whileLocking(event)
        case .here, .gone: break
        }
        if event == .touch { return touched() }
        let wasClosed = lidClosed
        lidClosed = if case .lid(let closed) = event { closed } else { hw.lidClosed() }
        if wasClosed, !lidClosed, plan.isGuarded { return finish(.opened) }
        if event == .slept { return finish(.slept) }
        // Whoever locks a Mac that only stays awake wants it to go on with what it is doing.
        if event == .locked, phase == .gone { return finish(.locked) }
        // It is about to sleep, as it should. If the user wanted it guarded, it is locked first.
        if lidClosed, !hw.docked(), !plan.withLidClosed { return finish(.closed) }
        // powerd writes the same switch, for example when the charger changes, and the Mac then sleeps within milliseconds.
        guard hold(), !plan.isGuarded || hw.watchdog(phase == .gone ? .gone(owedBrightness) : .here) else { return finish(.lostHold) }
        if let limit = limit() { return finish(limit) }
        if phase == .here {
            if !lidClosed { seenBrightness = owedBrightness ?? hw.brightness() ?? seenBrightness }
            let closedNow = lidClosed && (!wasClosed || !hw.docked())
            if plan.withLidClosed, closedNow { leave() }
        } else {
            if lidClosed, !wasClosed || event == .displays { quietUntil = max(quietUntil, hw.now().addingTimeInterval(Self.grace)) }
            if event == .displays { cover(.black) }
            addScreenIfNeeded()
        }
    }

    private func touched() {
        if phase == .gone, hw.now() >= quietUntil { finish(.touched) }
    }

    /// A closed lid can take the built-in screen away, and without any screen there is nothing to see or click.
    private func addScreenIfNeeded() {
        if lidClosed, !hw.hasScreen() { usesStandIn = hw.standInScreen(true) }
    }

    private func limit() -> Reason? {
        let power = hw.power(), heat = hw.heat()
        if hw.now() >= until { return .timeUp }
        if !power.charger, (power.percent ?? 0) <= settings.awayBattery { return .lowBattery }   // a battery it can't read counts as empty
        return isTooHot(heat, charger: power.charger) ? .tooHot : nil
    }

    private func isTooHot(_ heat: Heat, charger: Bool) -> Bool {
        let isShut = plan.withLidClosed && hw.lidClosed() && !hw.docked()
        hotSince = isShut && heat.level >= 2 ? hotSince ?? hw.now() : nil
        guard isShut else { return heat.level >= 4 || heat.level == 3 && !charger }
        return heat.level >= 3 || (heat.battery ?? 0) >= Self.hotBattery || hotSince.map { hw.now().timeIntervalSince($0) >= (charger ? Self.hotFor.charger : Self.hotFor.battery) } == true
    }

    private func cover(_ cover: Cover) {
        hw.cover(cover)
        if cover == .help {   // that one has something to read
            if let owedBrightness { _ = hw.setBrightness(owedBrightness) }
        } else if let level = owedBrightness ?? seenBrightness, hw.setBrightness(0) {
            owedBrightness = level
        }
    }

    // MARK: Ending

    static let lockChecks = 120, lockCheckEvery = Duration.milliseconds(50), lockAgainAfter = 40
    private static let sleepTries = 6, sleepTryEvery = Duration.seconds(5)

    private func finish(_ why: Reason) {
        let now = hw.now()
        // Someone who never left just gets their Mac back. An opened lid always locks, also at a desk.
        guard plan.isGuarded, phase == .gone || why == .opened || (lidClosed && !hw.docked()) else { return letGo(Ended(why: why, noticed: now, at: now)) }
        phase = .locking
        leaving = (why, now)
        cover(.blocking)
        if !hw.isLocked() { hw.lock() }   // here and not in the task: the Mac may be about to sleep
        hw.stopWork()
        ending = Task {
            for check in 1...Self.lockChecks {
                if letGoOnceLocked() { return }
                if check % Self.lockAgainAfter == 0 { hw.lock() }
                await hw.wait(Self.lockCheckEvery)
            }
            if !letGoOnceLocked() { stayCovered() }
        }
    }

    /// False while the Mac still has to lock.
    private func letGoOnceLocked() -> Bool {
        guard let leaving, phase == .locking || phase == .stuck else { return true }
        guard hw.isLocked() else { return false }
        letGo(Ended(why: leaving.why, noticed: leaving.noticed, at: hw.now(), locked: true))
        return true
    }

    /// macOS won't lock: let the Mac and its display sleep, and keep everything covered until it is locked after all.
    private func stayCovered() {
        phase = .stuck
        _ = hw.hold(.off)
        hw.sleepDisplay()
        cover(.help)
        if hw.lidClosed(), !hw.docked() { hw.sleepMac() }
    }

    /// A Mac that is stuck tries again with every tick. There is no last try: that would uncover an unlocked Mac.
    private func whileLocking(_ event: Event) {
        if letGoOnceLocked() { return }
        if event == .displays { cover(phase == .stuck ? .help : .blocking) }
        guard phase == .stuck else { return }
        _ = hw.hold(.off)   // at a desk this only works once the Mac has left it
        _ = hw.watchdog(.gone(owedBrightness))   // it goes on trying if the app dies now
        guard event == .tick else { return }
        hw.lock()
        if hw.lidClosed(), !hw.docked() { hw.sleepMac() }
    }

    /// The only place that uncovers the screen. The Mac is locked, or the user never left.
    private func letGo(_ outcome: Ended) {
        restoreBrightness()   // before the cover goes, and before the Mac may sleep
        hw.cover(nil)
        _ = hw.standInScreen(false)
        (phase, ended, leaving) = (.off, outcome, nil)
        putBack()
        sleeping = Task {
            for _ in 0..<Self.sleepTries where plan.isGuarded {   // otherwise macOS does that itself
                guard phase == .off, !Task.isCancelled, hw.lidClosed(), !hw.docked() else { return }
                hw.sleepMac()
                await hw.wait(Self.sleepTryEvery)
            }
        }
    }

    /// Puts back what can be put back now. The rest waits for something to change, without polling.
    private func putBack() {
        hw.stopListening()
        _ = hw.watchdog(nil)
        if isPutBack() { return }
        if let problem = listen(.little) { NSLog("Aurafall: \(problem)") }
    }

    /// Two things can have to wait: the brightness, for a screen that the closed lid took away, and the lid switch,
    /// for the Mac to leave a desk where macOS itself needs it.
    private func isPutBack() -> Bool {
        restoreBrightness()
        return hw.hold(.off) && owedBrightness == nil
    }

    private func restoreBrightness() {
        if let level = owedBrightness, hw.setBrightness(level) { owedBrightness = nil }
    }
}
