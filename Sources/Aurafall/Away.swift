import Foundation

/// Keeps the Mac awake and unlocked once the user has left, so Aurafall can go on working for their phone, and locks it when someone comes.
///
///     off → here (on, the user is still at the Mac) → gone (black screen) → locking → off
///
/// `gone` has one way out, whatever the reason: `locking`, which stays black until macOS says the Mac is locked.
@MainActor
final class Away: ObservableObject {
    static let shared = Away(.real)
    /// Then whoever speaks at the Mac isn't the user, and nobody there can call off a countdown. (Tests replace this.)
    static var isUserGone = { ![.off, .here].contains(shared.phase) }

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
        case turnedOff, opened, touched, locked, slept, lowBattery, tooHot, timeUp, lostHold

        var text: String {
            switch self {
            case .turnedOff: "you turned it off"
            case .opened: "the lid was opened"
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

    /// Without a touch for this long, the user has walked off with the lid open.
    static let walkedOff: TimeInterval = 5 * 60
    /// Closing the lid, clicking "I'm leaving now" and changing displays all move the pointer a little.
    static let grace: TimeInterval = 3

    @Published private(set) var phase = Phase.off
    @Published private(set) var ended: Ended?
    private(set) var lidClosed = false
    private(set) var usesStandIn = false
    private(set) var until = Date.distantPast
    /// The lock under way, and sending a closed Mac to sleep after it. Both give up after a fixed number of tries.
    private(set) var ending: Task<Void, Never>?, sleeping: Task<Void, Never>?

    private let hw: AwayHardware
    private var settings: AppSettings { .shared }
    private var lastTouch = Date.distantPast, quietUntil = Date.distantPast
    private var seenBrightness: Float?, owedBrightness: Float?
    private var leaving: (why: Reason, noticed: Date)?

    init(_ hardware: AwayHardware) { hw = hardware }

    var isOn: Bool { phase == .here || phase == .gone }
    var hasScreen: Bool { hw.hasScreen() }
    var isLidOpen: Bool { !hw.lidClosed() }

    // MARK: On and off

    func start() throws {
        if isOn { return }
        guard phase == .off else { throw ToolError.failed("The Mac is being locked. Sign in, then turn away mode on again.") }
        if hw.isLocked() { throw ToolError.failed("Your Mac is locked, so \(AppName.current) can't use your apps. Sign in on it first, then turn on away mode.") }
        if let problem = hw.cannotLock() { throw ToolError.failed(problem) }
        until = hw.now().addingTimeInterval(settings.awayHours * 3600)
        switch limit() {
        case .lowBattery: throw ToolError.failed("The battery is too low for away mode. Plug in the charger first.")
        case .some: throw ToolError.failed("The Mac is too hot for away mode. Let it cool down first.")
        case nil: break
        }
        // The watchdog comes first, so from here on a crash can't leave the Mac awake.
        if !hw.watchdog(.here) { return try giveUp("Couldn't start the helper that keeps away mode safe.") }
        if let problem = listen(all: true) { return try giveUp(problem) }
        if !hw.holdAwake(true) { return try giveUp("macOS didn't let \(AppName.current) keep the Mac awake.") }
        sleeping?.cancel()
        (lidClosed, usesStandIn, ended, lastTouch) = (hw.lidClosed(), false, nil, hw.now())
        seenBrightness = owedBrightness ?? hw.brightness()
        phase = .here
        if lidClosed, !hw.docked() { leave() }
    }

    func end() { if isOn { finish(.turnedOff) } }

    /// The user has gone: the screen goes black, and from now on an opened lid or a touch locks the Mac.
    func leave() {
        guard phase == .here else { return }
        phase = .gone
        hw.handOver()
        quietUntil = hw.now().addingTimeInterval(Self.grace)
        cover(.black)
        guard hw.watchdog(.gone(owedBrightness)) else { return finish(.lostHold) }
        addScreenIfNeeded()
    }

    /// After a crash that took the watchdog with it, a closed lid could still leave the Mac awake.
    func recover() { if phase == .off { putBack() } }

    private func giveUp(_ why: String) throws {
        putBack()
        throw ToolError.failed(why)
    }

    private func listen(all: Bool) -> String? { hw.listen(all) { [weak self] in self?.handle($0) } }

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
        if wasClosed, !lidClosed { return finish(.opened) }
        if event == .slept { return finish(.slept) }
        if event == .locked { return finish(.locked) }
        // powerd writes the same switch, for example when the charger changes, and the Mac then sleeps within milliseconds.
        guard hw.holdAwake(true), hw.watchdog(phase == .gone ? .gone(owedBrightness) : .here) else { return finish(.lostHold) }
        if let limit = limit() { return finish(limit) }
        if phase == .here {
            if !lidClosed { seenBrightness = owedBrightness ?? hw.brightness() ?? seenBrightness }
            let closedNow = lidClosed && (!wasClosed || !hw.docked())
            if closedNow || hw.now().timeIntervalSince(lastTouch) >= Self.walkedOff { leave() }
        } else if event == .displays {
            if lidClosed { quietUntil = hw.now().addingTimeInterval(Self.grace) }
            cover(.black)
            addScreenIfNeeded()
        } else {
            addScreenIfNeeded()
        }
    }

    private func touched() {
        if phase == .here { lastTouch = hw.now() } else if hw.now() >= quietUntil { finish(.touched) }
    }

    /// A closed lid can take the built-in screen away, and without any screen there is nothing to see or click.
    private func addScreenIfNeeded() {
        if lidClosed, !hw.hasScreen() { usesStandIn = hw.standInScreen(true) }
    }

    private func limit() -> Reason? {
        let power = hw.power(), heat = hw.heat()
        if hw.now() >= until { return .timeUp }
        if !power.charger, (power.percent ?? 0) <= settings.awayBattery { return .lowBattery }   // a battery it can't read counts as empty
        return heat == .critical || (heat == .serious && !power.charger) ? .tooHot : nil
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
        guard phase == .gone || why == .opened || (lidClosed && !hw.docked()) else { return letGo(Ended(why: why, noticed: now, at: now)) }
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
        _ = hw.holdAwake(false)
        hw.sleepDisplay()
        cover(.help)
        if hw.lidClosed(), !hw.docked() { hw.sleepMac() }
    }

    /// A Mac that is stuck tries again with every tick. There is no last try: that would uncover an unlocked Mac.
    private func whileLocking(_ event: Event) {
        if letGoOnceLocked() { return }
        if event == .displays { cover(phase == .stuck ? .help : .blocking) }
        guard phase == .stuck else { return }
        _ = hw.holdAwake(false)   // at a desk this only works once the Mac has left it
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
            for _ in 0..<Self.sleepTries {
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
        if let problem = listen(all: false) { NSLog("Aurafall: \(problem)") }
    }

    /// Two things can have to wait: the brightness, for a screen that the closed lid took away, and the lid switch,
    /// for the Mac to leave a desk where macOS itself needs it.
    private func isPutBack() -> Bool {
        restoreBrightness()
        return hw.holdAwake(false) && owedBrightness == nil
    }

    private func restoreBrightness() {
        if let level = owedBrightness, hw.setBrightness(level) { owedBrightness = nil }
    }
}
