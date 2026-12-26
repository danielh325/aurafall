import AppKit
import Testing
@testable import Aurafall

/// A MacBook for away mode that exists only in memory. Time passes only while something waits.
@MainActor
private final class PretendMacBook {
    var lidClosed = false, docked = false, screen = true, percent: Int? = 80, charger = true, heat = ProcessInfo.ThermalState.nominal
    var cannotLock: String?, cannotListen: String?, refusesHold = false, watchdogDead = false, standInWorks = true, brightnessWorks = true
    /// Seconds macOS takes to lock; nil means it doesn't.
    var locksAfter: Double? = 1
    var clock = Date(timeIntervalSince1970: 0), sleptFor = 0.0
    /// The lid switch, which outlives the app, and since when it is on.
    var held = false, heldSince = 0.0
    /// What the watchdog heard last.
    var word: AwayWatchdog.Word?
    private(set) var log: [String] = [], cover: Away.Cover?, level: Float = 0.7, standIn = false
    private(set) var tell: ((Away.Event) -> Void)?, hearsTouches = false
    private var lockedAt: Date?, plan: [(at: Date, what: () -> Void)] = []
    /// Set the moment the screen is uncovered after the user had left, unless the Mac is locked.
    private(set) var exposed = false
    private var waits = 0

    var isLocked: Bool { lockedAt.map { $0 <= clock } ?? false }
    func signIn() { lockedAt = nil }
    func lockByHand() { lockedAt = clock }
    func after(_ seconds: Double, _ what: @escaping () -> Void) { plan.append((clock.addingTimeInterval(seconds), what)) }

    func close(screenStays: Bool = true) { (lidClosed, screen) = (true, screenStays); tell?(.lid(closed: true)) }
    func open() { (lidClosed, screen) = (false, true); tell?(.lid(closed: false)) }
    func pass(_ seconds: Double) { clock += seconds; tell?(.tick) }

    lazy var away = Away(hardware)
    lazy var hardware = AwayHardware(
        lidClosed: { self.lidClosed }, docked: { self.docked }, hasScreen: { self.screen || self.standIn }, isLocked: { self.isLocked },
        power: { (self.percent, self.charger) }, heat: { self.heat }, cannotLock: { self.cannotLock },
        listen: { (self.hearsTouches, self.tell) = ($0, $1); return self.cannotListen }, stopListening: { (self.hearsTouches, self.tell) = (false, nil) },
        holdAwake: { on in
            self.log.append(on ? "hold" : "release")
            if on ? self.refusesHold : self.docked && self.held { return false }
            if on != self.held { self.heldSince = on ? self.clock.timeIntervalSince1970 + 1 : 0 }
            self.held = on
            return true
        },
        watchdog: { self.word = $0; return !self.watchdogDead },
        brightness: { self.screen ? self.level : nil },
        setBrightness: { if self.screen, self.brightnessWorks { self.level = $0 }; return self.screen && self.brightnessWorks },
        cover: { new in
            if new == nil, self.cover != nil, !self.isLocked { self.exposed = true }
            self.cover = new
        },
        standInScreen: { self.standIn = $0 && self.standInWorks; return self.standIn },
        lock: { self.log.append("lock"); if self.lockedAt == nil, let wait = self.locksAfter { self.lockedAt = self.clock + wait } },
        sleepDisplay: { self.log.append("display off") }, sleepMac: { self.log.append("sleep") }, handOver: { self.log.append("hand over") }, stopWork: { self.log.append("stop work") },
        now: { self.clock }, wait: { await self.wait($0) })

    func wait(_ time: Duration) async {
        advance(time / .seconds(1))
        await Task.yield()
    }

    func advance(_ seconds: Double) {
        waits += 1
        // No real time passes here, so a loop without an end would spin for ever and block everyone else's tests.
        precondition(waits < 20_000, "Something in away mode never ends: \(away.phase), \(log.suffix(5))")
        clock += seconds
        let due = plan.filter { $0.at <= clock }
        plan.removeAll { $0.at <= clock }
        due.forEach { $0.what() }
    }

    func settle() async { await away.ending?.value; await away.sleeping?.value }
}

@MainActor @Test func openingTheLidLocksBeforeAnythingIsVisible() async throws {
    let mac = PretendMacBook()
    try mac.away.start()
    #expect(mac.away.phase == .here && mac.held && mac.cover == nil && mac.word == .here)
    #expect(!mac.log.contains("hand over"))
    mac.close()
    #expect(mac.away.phase == .gone && mac.cover == .black && mac.level == 0 && mac.word == .gone(0.7) && mac.log.contains("hand over"))
    mac.pass(3600)
    #expect(mac.away.isOn && mac.held)
    mac.open()
    #expect(mac.away.phase == .locking && !mac.away.isOn && mac.cover == .blocking && mac.log.suffix(2) == ["lock", "stop work"])
    await mac.settle()
    #expect(mac.away.phase == .off && mac.isLocked && !mac.exposed && mac.cover == nil && mac.level == 0.7 && !mac.held && mac.word == nil && mac.tell == nil)
    #expect(mac.away.ended?.why == .opened && mac.away.ended?.locked == true && !mac.log.contains("sleep"))
}

@MainActor @Test func openingAtOnceLocksTooButClosingTheLidIsNoTouch() async throws {
    let mac = PretendMacBook()
    try mac.away.start()
    mac.close()
    mac.tell?(.touch)
    #expect(mac.away.phase == .gone)
    mac.open()
    await mac.settle()
    #expect(mac.isLocked && mac.away.ended?.why == .opened && !mac.exposed)
}

@MainActor @Test func touchesLockOnlyAfterTheUserHasLeft() async throws {
    let mac = PretendMacBook()
    try mac.away.start()
    for _ in 0..<60 { mac.clock += 60; mac.tell?(.touch); mac.tell?(.tick) }   // an hour of normal use
    #expect(mac.away.phase == .here && mac.cover == nil)
    mac.away.leave()
    mac.clock += Away.grace - 0.1
    mac.tell?(.touch)
    #expect(mac.away.phase == .gone && mac.cover == .black)
    mac.clock += 0.2
    mac.tell?(.touch)
    #expect(mac.away.phase == .locking)
    await mac.settle()
    #expect(mac.isLocked && mac.away.ended?.why == .touched && !mac.exposed)
}

@MainActor @Test func walkingOffWithTheLidOpenCountsAsLeaving() async throws {
    let mac = PretendMacBook()
    try mac.away.start()
    mac.pass(Away.walkedOff - 1)
    #expect(mac.away.phase == .here)
    mac.pass(1)
    #expect(mac.away.phase == .gone && mac.cover == .black)
}

@MainActor @Test(arguments: [Away.Reason.lowBattery, .tooHot, .timeUp, .slept, .locked, .lostHold, .turnedOff])
func everyOtherEndingLocksAndLetsAClosedMacSleep(_ why: Away.Reason) async throws {
    let mac = PretendMacBook()
    try mac.away.start()
    mac.close()
    switch why {
    case .lowBattery: (mac.charger, mac.percent) = (false, 21); mac.tell?(.power); #expect(mac.away.isOn); mac.percent = 20; mac.tell?(.power)
    case .tooHot: mac.heat = .serious; mac.pass(5); #expect(mac.away.isOn); mac.heat = .critical; mac.pass(5)
    case .timeUp: mac.pass(12 * 3600 - 1); #expect(mac.away.isOn); mac.pass(1)
    case .slept: mac.tell?(.slept)
    case .locked: mac.lockByHand(); mac.tell?(.locked)
    case .lostHold: mac.refusesHold = true; mac.tell?(.power)
    default: mac.away.end()
    }
    #expect(!mac.away.isOn && mac.cover != nil)
    await mac.settle()
    #expect(mac.away.ended?.why == why && mac.isLocked && !mac.exposed && !mac.held && mac.log.contains("sleep"))
    // Locked first, and only then allowed to sleep.
    if let lock = mac.log.lastIndex(of: "lock"), let release = mac.log.lastIndex(of: "release") { #expect(lock < release) }
}

@MainActor @Test func someoneWhoNeverLeftIsNotLockedOut() async throws {
    for spoil in [{ $0.heat = .critical }, { $0.charger = false; $0.percent = nil }, { $0.watchdogDead = true }] as [(PretendMacBook) -> Void] {
        let mac = PretendMacBook()
        try mac.away.start()
        spoil(mac)
        mac.tell?(.tick)
        await mac.settle()
        #expect(mac.away.phase == .off && !mac.isLocked && mac.level == 0.7 && !mac.held && mac.word == nil && !mac.log.contains("sleep"))
    }
}

@MainActor @Test func aChargerChangeTakesTheHoldBackAtOnce() throws {
    let mac = PretendMacBook()
    try mac.away.start()
    mac.close()
    let holds = mac.log.filter { $0 == "hold" }.count
    mac.charger = false
    mac.tell?(.power)
    #expect(mac.log.filter { $0 == "hold" }.count == holds + 1 && mac.away.phase == .gone)
    mac.watchdogDead = true
    mac.tell?(.tick)
    #expect(mac.away.phase == .locking)   // nobody would clean up after a crash any more
}

@MainActor @Test func aMacThatWontLockStaysBlackAndMaySleep() async throws {
    for (closed, docked) in [(false, false), (true, false), (true, true)] {
        let mac = PretendMacBook()
        mac.locksAfter = nil
        try mac.away.start()
        mac.close()
        mac.docked = docked
        if closed { mac.away.end() } else { mac.open() }
        await mac.settle()
        #expect(mac.away.phase == .stuck && !mac.away.isOn && mac.cover == .help && mac.held == docked && mac.level == 0.7)
        #expect(mac.log.contains("display off") && mac.log.contains("sleep") == (closed && !docked))
        mac.docked = false   // carried away from the desk
        mac.word = nil
        mac.tell?(.displays)
        #expect(!mac.held && mac.word == .gone(0.7))   // and the watchdog still knows that the user has left
        for _ in 0..<500 { mac.pass(5) }   // it keeps trying, and never uncovers an unlocked Mac
        mac.tell?(.displays)
        #expect(mac.away.phase == .stuck && mac.cover == .help && !mac.exposed && mac.log.filter { $0 == "lock" }.count > 500)
        #expect(throws: ToolError.self) { try mac.away.start() }
        mac.lockByHand()   // Control-Command-Q
        mac.tell?(.locked)
        #expect(mac.away.phase == .off && mac.cover == nil && !mac.exposed && mac.away.ended?.locked == true && mac.word == nil)
        await mac.settle()
    }
}

@MainActor @Test func refusesToStartWhenItWouldNotBeSafe() {
    let refusals: [(PretendMacBook) -> Void] = [
        { $0.lockByHand() }, { $0.cannotLock = "No." }, { $0.cannotListen = "No." }, { $0.watchdogDead = true }, { $0.refusesHold = true },
        { $0.charger = false; $0.percent = 20 }, { $0.charger = false; $0.percent = nil }, { $0.heat = .critical }, { $0.charger = false; $0.heat = .serious },
    ]
    for spoil in refusals {
        let mac = PretendMacBook()
        spoil(mac)
        #expect(throws: ToolError.self) { try mac.away.start() }
        #expect(mac.away.phase == .off && !mac.held && mac.word == nil && mac.tell == nil && mac.cover == nil)
    }
}

@MainActor @Test func aStandInScreenReplacesOneTheLidTookAway() async throws {
    let mac = PretendMacBook()
    try mac.away.start()
    mac.close()
    #expect(!mac.standIn && mac.hearsTouches)
    mac.screen = false
    mac.tell?(.displays)
    #expect(mac.standIn && mac.away.usesStandIn && mac.away.hasScreen)
    mac.away.end()
    await mac.settle()
    // Locked and asleep. Only the brightness is left, for when the lid opens, and nothing polls for that or watches the keyboard.
    #expect(!mac.standIn && mac.isLocked && !mac.held && mac.level == 0 && mac.tell != nil && !mac.hearsTouches)
    #expect(mac.log.filter { $0 == "sleep" }.count == 6)   // this Mac ignores it, and it isn't asked for ever
    mac.tell?(.power)
    #expect(mac.tell != nil)
    (mac.lidClosed, mac.screen) = (false, true)
    mac.tell?(.displays)
    #expect(mac.level == 0.7 && mac.tell == nil)
}

@MainActor @Test func aBrightnessThatCantBeSetIsNotWaitedFor() async throws {
    let mac = PretendMacBook()
    mac.brightnessWorks = false
    try mac.away.start()
    mac.close()
    #expect(mac.cover == .black)
    mac.open()
    await mac.settle()
    #expect(mac.away.phase == .off && !mac.exposed && mac.tell == nil)
}

@MainActor @Test func atADeskAClosedLidIsNormalUse() async throws {
    let mac = PretendMacBook()
    (mac.lidClosed, mac.docked) = (true, true)
    try mac.away.start()
    mac.tell?(.tick)
    #expect(mac.away.phase == .here && mac.cover == nil)
    mac.docked = false   // the display was unplugged, so nobody is at the desk
    mac.tell?(.displays)
    #expect(mac.away.phase == .gone)
    await mac.settle()

    let opened = PretendMacBook()
    (opened.lidClosed, opened.docked) = (true, true)
    try opened.away.start()
    opened.open()   // an opened lid locks, wherever the Mac is
    #expect(opened.away.phase == .locking && opened.cover == .blocking)
    await opened.settle()
    #expect(opened.isLocked && opened.away.ended?.why == .opened && !opened.exposed)

    let desk = PretendMacBook()
    (desk.lidClosed, desk.docked) = (true, true)
    try desk.away.start()
    desk.away.end()
    await desk.settle()
    #expect(desk.away.phase == .off && !desk.isLocked && desk.cover == nil && !desk.log.contains("sleep") && desk.word == nil)
    #expect(desk.held && !desk.hearsTouches)   // macOS needs the switch until the display is unplugged
    desk.tell?(.power)
    #expect(desk.held)
    desk.docked = false
    desk.tell?(.displays)
    #expect(!desk.held && desk.tell == nil)
}

@MainActor @Test func aSwitchLeftOverFromACrashIsPutBackAtTheNextStart() {
    let mac = PretendMacBook()
    mac.held = true
    mac.away.recover()
    #expect(!mac.held && mac.tell == nil && mac.away.phase == .off)
    (mac.held, mac.docked) = (true, true)
    mac.away.recover()
    #expect(mac.held && mac.tell != nil && !mac.hearsTouches)
    mac.docked = false
    mac.tell?(.power)
    #expect(!mac.held && mac.tell == nil)
}

/// Whatever happens in whatever order: once the user has left, the screen is never uncovered on an unlocked Mac, and a closed Mac never stays awake.
@MainActor @Test func noOrderOfEventsLeavesTheMacOpen() async throws {
    var random = SeededNumbers(seed: 7)
    var endings: Set<String> = []
    for run in 0..<3000 {
        let mac = PretendMacBook()
        mac.locksAfter = [0, 0.5, 1, 4, 9, nil].randomElement(using: &random)!
        mac.standInWorks = Bool.random(using: &random)
        mac.brightnessWorks = Int.random(in: 0..<5, using: &random) > 0
        (mac.lidClosed, mac.docked) = (Int.random(in: 0..<3, using: &random) == 0, Int.random(in: 0..<3, using: &random) == 0)
        try mac.away.start()
        var history: [Int] = [], hadLeft = mac.away.phase == .gone
        for _ in 0..<12 where mac.away.phase != .off {
            history.append(.random(in: 0..<14, using: &random))
            switch history.last! {
            case 0: mac.close()
            case 1: mac.close(screenStays: false)
            case 2:
                let mustLock = mac.away.isOn && mac.lidClosed
                mac.open()
                #expect(!mustLock || mac.away.phase == .locking, "run \(run): \(history)")
            case 3: mac.tell?(.touch)
            case 4: mac.pass(.random(in: 0...400, using: &random))
            case 5: mac.charger.toggle(); mac.tell?(.power)
            case 6: mac.percent = [nil, 5, 19, 60].randomElement(using: &random)!; mac.tell?(.power)
            case 7: mac.docked.toggle(); mac.tell?(.displays)
            case 8: mac.heat = [.nominal, .serious, .critical].randomElement(using: &random)!; mac.tell?(.tick)
            case 9: mac.tell?(.slept)
            case 10: mac.away.leave()
            case 11: mac.refusesHold = Bool.random(using: &random); mac.tell?(.tick)
            case 12: mac.screen.toggle(); mac.tell?(.displays)
            default: if Bool.random(using: &random) { await mac.wait(.seconds(1)) } else { mac.away.end() }
            }
            hadLeft = hadLeft || mac.away.phase == .gone
            #expect(!mac.exposed, "run \(run): \(history)")
        }
        mac.away.end()
        await mac.settle()
        let wasStuck = mac.away.phase == .stuck
        if wasStuck {
            #expect(mac.cover == .help && (!mac.held || mac.docked), "run \(run): \(history)")
            for _ in 0..<3 { mac.pass(5) }
            if mac.away.phase == .stuck { mac.lockByHand(); mac.tell?(.locked) }
            await mac.settle()
        }
        #expect(mac.away.phase == .off && !mac.exposed && mac.cover == nil && mac.word == nil && !mac.hearsTouches && (!hadLeft || mac.isLocked), "run \(run): \(history)")
        if !mac.docked { #expect(!mac.held && (!mac.lidClosed || mac.log.contains("sleep")), "run \(run): \(history)") }
        // Whatever had to wait is done as soon as the lid is open and the Mac away from its desk.
        (mac.docked, mac.lidClosed, mac.screen) = (false, false, true)
        mac.tell?(.displays)
        #expect(!mac.held && mac.tell == nil && mac.level == 0.7, "run \(run): \(history)")
        endings.insert("\(mac.away.ended!.why)" + (wasStuck ? ", stuck" : ""))
    }
    #expect(endings.count > 10, "\(endings)")   // it went everywhere, not down one path 3000 times
}

private struct SeededNumbers: RandomNumberGenerator {
    var seed: UInt64
    mutating func next() -> UInt64 {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return (seed ^ (seed >> 29)) &* 0xBF58476D1CE4E5B9
    }
}

// MARK: Watchdog

@Test func watchdogRemembersTheLastWholeWord() throws {
    #expect(AwayWatchdog.Word("gone 0.25") == .gone(0.25) && AwayWatchdog.Word("gone ") == .gone(nil) && AwayWatchdog.Word("x") == nil)
    func last(_ text: String, close: Bool) throws -> AwayWatchdog.Word {
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: Data(text.utf8))
        if close { try pipe.fileHandleForWriting.close() }
        return withExtendedLifetime(pipe) { AwayWatchdog.lastWord(from: pipe.fileHandleForReading.fileDescriptor, silence: .milliseconds(100)) }
    }
    #expect(try last("here\ngone 0.5\nhe", close: true) == .gone(0.5))
    #expect(try last("gone 0.5\nhere\n", close: true) == .here)
    #expect(try last("", close: true) == .here)
    #expect(try last("gone 0.5\n", close: false) == .gone(0.5))   // the app is still there but says nothing any more
}

#if DEBUG   // elsewhere there is no rehearsal, and the whole app would start
/// The real program, killed for real. Its watchdog writes a file instead of locking anything.
@Test(arguments: [SIGKILL, SIGTERM, SIGSEGV, SIGSTOP]) func watchdogOutlivesTheApp(_ how: Int32) async throws {
    let program = Bundle(for: PretendMacBook.self).bundleURL.deletingLastPathComponent().appending(path: "Aurafall")   // built next to the tests
    let file = FileManager.default.temporaryDirectory.appending(path: "away-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    let app = Process(), output = Pipe(), silence = how == SIGSTOP ? "2" : "30"   // an app that hangs is only silent
    (app.executableURL, app.arguments, app.standardOutput, app.standardError) = (program, ["--away-rehearsal", file.path, silence], output, FileHandle.nullDevice)
    try app.run()
    var pids: [pid_t] = []
    func readPIDs(_ count: Int) throws {
        while pids.count < count {
            let data = output.fileHandleForReading.availableData
            try #require(!data.isEmpty)
            pids += String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
        }
    }
    defer { (pids + [app.processIdentifier]).forEach { kill($0, SIGKILL) } }
    func written() -> Bool { (try? String(contentsOf: file, encoding: .utf8)) == "gone 0.5\n" }
    func ignoresQuitting(_ pid: pid_t) -> Bool {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        return sysctl(&name, 4, &info, &size, nil, 0) == 0 && info.kp_proc.p_sigignore & (1 << (SIGTERM - 1)) != 0
    }
    /// A busy Mac gets time; a watchdog that only notices the 30 seconds of silence doesn't.
    func wait(until isDone: () -> Bool) async throws {
        for _ in 0..<2000 where !isDone() { try await Task.sleep(for: .milliseconds(5)) }
    }

    try readPIDs(2)
    kill(pids[1], SIGKILL)   // the app notices a dead watchdog and starts another
    try readPIDs(3)
    try await wait { ignoresQuitting(pids[2]) }
    #expect(ignoresQuitting(pids[2]))   // "killall Aurafall" must not stop it together with the app
    kill(pids[2], SIGTERM)
    #expect(!written())
    let start = Date()
    kill(app.processIdentifier, how)
    try await wait(until: written)
    let took = Date().timeIntervalSince(start)
    #expect(written())
    #expect(kill(pids[0], 0) == 0)   // another child of the app was still running, and didn't keep the pipe open
    #expect(how != SIGSTOP || took > 0.5)
    print("watchdog acted \(Int(took * 1000)) ms after signal \(how)")
}
#endif

/// What the real watchdog does then, on the pretend Mac.
@MainActor @Test func theWatchdogFinishesWhatTheAppCannot() {
    /// The app dies with these last words. Whatever is planned with `after` happens while the watchdog works.
    func dies(saying last: AwayWatchdog.Word, _ prepare: (PretendMacBook) -> Void) -> PretendMacBook {
        let mac = PretendMacBook()
        _ = mac.hardware.holdAwake(true)
        prepare(mac)
        AwayWatchdog.makeSafe(after: last, mac.hardware, heldSince: { mac.heldSince }, wait: mac.advance)
        return mac
    }
    let gone = dies(saying: .gone(0.7)) { $0.lidClosed = true; _ = $0.hardware.setBrightness(0) }
    #expect(gone.isLocked && !gone.held && gone.level == 0.7 && gone.log == ["hold", "lock", "release", "sleep"])

    let stillHere = dies(saying: .here) { _ in }
    #expect(!stillHere.isLocked && !stillHere.held && stillHere.log == ["hold", "release"])

    let screenAway = dies(saying: .gone(0.7)) { mac in   // the brightness has to wait for the lid
        _ = mac.hardware.setBrightness(0)
        (mac.lidClosed, mac.screen) = (true, false)
        mac.after(300) { #expect(!mac.held && mac.level == 0); mac.open() }
    }
    #expect(screenAway.isLocked && screenAway.level == 0.7)

    let refuses = dies(saying: .gone(0.7)) { $0.locksAfter = nil; $0.lidClosed = true; _ = $0.hardware.setBrightness(0) }
    #expect(!refuses.held && refuses.level == 0 && refuses.log.suffix(3) == ["display off", "release", "sleep"])

    let desk = dies(saying: .here) { mac in
        (mac.lidClosed, mac.docked) = (true, true)
        mac.after(3600) { #expect(mac.held && !mac.log.contains("sleep")); mac.docked = false }
    }
    #expect(!desk.held && desk.log.last == "sleep" && !desk.log.contains("lock"))

    let onAgain = dies(saying: .here) { mac in   // the app was opened again, with away mode on, before the Mac left its desk
        (mac.lidClosed, mac.docked) = (true, true)
        mac.after(60) { mac.heldSince = 999 }
        mac.after(90) { mac.docked = false }
    }
    #expect(onAgain.held && !onAgain.log.contains("sleep"))

    let staysForever = dies(saying: .here) { ($0.lidClosed, $0.docked) = (true, true) }
    #expect(staysForever.held && staysForever.clock.timeIntervalSince1970 == 24 * 3600)   // it does give up
}

// MARK: The parts of macOS it needs

@MainActor @Test func macOSStillHasWhatAwayModeNeeds() {
    #expect(AwayCalls.lockScreen != nil && AwayCalls.getBrightness != nil && AwayCalls.putBrightness != nil)
    let parts = StandInScreen.parts()   // builds the description only; no screen is created
    #expect(parts?.descriptor.value(forKey: "maxPixelsWide") as? Int == 3024 && parts?.descriptor.value(forKey: "vendorID") as? UInt32 == StandInScreen.vendor)
    let mode = (parts?.settings.value(forKey: "modes") as? [NSObject])?.first
    #expect(mode?.value(forKey: "width") as? Int == 1512 && mode?.value(forKey: "height") as? Int == 982 && mode?.value(forKey: "refreshRate") as? Double == 60)
}

// MARK: Try it

@MainActor @Test func tryItSaysWhatHappened() async throws {
    let mac = PretendMacBook()
    mac.locksAfter = 0.8
    let sizes = CGSize(width: 1024, height: 665)
    let check = AwayCheck(mac.away, look: { .init(size: sizes, isBlank: !mac.away.hasScreen) }, sleptSoFar: { mac.sleptFor }, now: { mac.clock }, wait: { await mac.wait($0) })
    mac.after(5) { #expect(check.step == .closeLid); mac.close() }
    mac.after(20) { #expect(check.step == .closed) }
    mac.after(38) { mac.open() }
    await check.run()
    guard case .done(let lines) = check.step else { Issue.record("\(check.step)"); return }
    #expect(lines.count == 4 && lines.allSatisfy(\.good), "\(lines)")
    #expect(lines[0].text == "Your Mac stayed awake for all 33 seconds with the lid closed." && lines[2].text == "Screenshots worked.")
    #expect(lines[3].text.hasPrefix("Your Mac was locked 0.") && lines[3].text.hasSuffix("seconds after you opened the lid."))

    mac.signIn()
    mac.after(5) { mac.close(screenStays: false) }
    mac.standInWorks = false
    mac.after(20) { mac.sleptFor = 12 }
    mac.after(40) { mac.open() }
    await check.run()
    guard case .done(let bad) = check.step else { Issue.record("\(check.step)"); return }
    #expect(bad.prefix(3).allSatisfy { !$0.good } && bad[0].text.contains("slept for 12 seconds") && bad[2].text.contains("empty") && bad[3].good, "\(bad)")

    mac.signIn()
    (mac.sleptFor, mac.standInWorks) = (0, true)
    mac.locksAfter = 0.1
    for later in [0.0, 3] {   // asleep as the lid closes, or a little later, until it is opened
        mac.signIn()
        mac.sleptFor = 0
        func sleep() { mac.tell?(.slept); mac.clock += 30; mac.sleptFor = 30; mac.open() }
        mac.after(5) { mac.close(); if later == 0 { sleep() } }
        if later > 0 { mac.after(5 + later) { sleep() } }
        await check.run()
        guard case .done(let asleep) = check.step else { Issue.record("\(check.step)"); return }
        #expect(asleep.count == 3 && asleep[0].text == "Your Mac slept for 30 seconds of the \(later == 0 ? 30 : 33) seconds, so Aurafall couldn't work then.", "\(asleep)")
        #expect(asleep[1].text == "It ended too soon to see whether screenshots work." && asleep[2].good && asleep[2].text.contains("locked 0."), "\(asleep)")
    }

    mac.signIn()
    await check.run()   // never closed
    #expect(check.step == .failed("The lid wasn't closed, so there is nothing to report.") && mac.away.phase == .off && !mac.isLocked)
    mac.after(2) { mac.close() }
    mac.after(6) { mac.open() }
    await check.run()
    guard case .done(let short) = check.step else { Issue.record("\(check.step)"); return }
    #expect(!short[0].good && short[0].text.contains("only closed for"))

    mac.signIn()
    mac.after(2) { mac.away.end() }
    await check.run()
    #expect(check.step == .failed("It ended early: you turned it off."))
}

@MainActor @Test func tryItEndsByItself() async throws {
    func result(_ mac: PretendMacBook) async -> [AwayCheck.Line] {
        let check = AwayCheck(mac.away, look: { .init(size: .zero, isBlank: false) }, sleptSoFar: { mac.sleptFor }, now: { mac.clock }, wait: { await mac.wait($0) })
        mac.after(5) { mac.close() }
        await check.run()
        guard case .done(let lines) = check.step else { Issue.record("\(check.step)"); return [] }
        return lines
    }
    let forgotten = PretendMacBook()   // nobody opens the lid again
    let lines = await result(forgotten)
    #expect(lines.count == 4 && lines.allSatisfy(\.good) && lines[3].text.hasSuffix("after the test ended."), "\(lines)")
    await forgotten.settle()
    #expect(!forgotten.held && forgotten.isLocked && forgotten.log.contains("sleep"))

    let stuck = PretendMacBook()
    stuck.locksAfter = nil
    #expect(await result(stuck).last == .init(good: false, text: "Your Mac didn't lock. Don't use away mode on this Mac."))
    await stuck.settle()
    #expect(stuck.away.phase == .stuck && !stuck.exposed)
}

@Test func tellsAnEmptyScreenshotFromARealOne() throws {
    func picture(_ draw: (CGContext) -> Void) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 1024, height: 665, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        draw(context)
        return try #require(context.makeImage())
    }
    #expect(AwayCheck.Look(try picture { _ in }) == .init(size: CGSize(width: 1024, height: 665), isBlank: true))
    #expect(!AwayCheck.Look(try picture { $0.setFillColor(.white); $0.fill(CGRect(x: 0, y: 640, width: 1024, height: 25)) }).isBlank)   // just a menu bar
}

@Test func leavingTurnsOnAwayMode() {
    func route(_ s: String) -> QuickRoute? { QuickRoute.parse(s) { _ in nil } }
    for s in ["I'm leaving, keep working", "I’m leaving now, please keep working.", "Hey Aurafall, I am heading out so keep going", "Keep working while I'm away", "turn on away mode", "Turn away mode on please"] {
        #expect(route(s) == .away(true), "\(s)")
    }
    #expect(route("Turn off away mode.") == .away(false) && route("switch away mode off") == .away(false))
    for s in ["keep working", "keep going", "I'm leaving", "I'm leaving, finish the report", "I'm leaving, keep working on the slides", "what is away mode"] { #expect(route(s) == nil, "\(s)") }
    #expect(!QuickRoute.away(true).claudeCanRetry)
}
