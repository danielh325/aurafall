import AppKit
import Testing
@testable import Aurafall

/// A Mac with a lock screen that exists only in memory: a password field that takes keys the way the real one does.
@MainActor
final class PretendLockScreen {
    static let pid: pid_t = 639, right = "correct horse 🔋 báttery"

    var locked: Bool? = true, mayType = true, saved: String? = right, unreadable = false, check: Unlock.Check?, opens = true, keepsIt = false, locks = true
    /// The recorded voice now and when the password was saved, and whether the owner is the one who speaks.
    var voice = "mine", savedVoice: String? = "mine", isOwner = true, listened = 0
    var screenAfter = 0.0, comesAfter: Double? = 0.2, isSaving = false
    var field = ""
    private(set) var clock = 0.0, wrong = 0, entered = 0, keys: [Unlock.Key] = [], reads: [Bool] = [], woken = 0
    /// What reached another app than the lock screen. It must stay empty.
    private(set) var leaked: [Unlock.Key] = []
    /// The app in front: the lock screen, unless something else comes up.
    var front: pid_t? = pid
    var beforeKey: ((Int) -> Void)?, whileWaiting: ((Double) -> Void)?

    lazy var unlock = Unlock(hardware)
    lazy var hardware = UnlockHardware(
        isLocked: { self.locked }, mayType: { self.mayType }, isSaved: { self.saved != nil },
        password: { try await self.read($0) },
        save: {
            if self.keepsIt { throw ToolError.failed("The keychain said no.") }
            self.saved = $0.isEmpty ? nil : $0
        },
        check: { await self.isRight($0) },
        isOwner: { _ in await self.listen() },
        voice: { self.voice }, savedVoice: { self.savedVoice }, saveVoice: { self.savedVoice = $0.isEmpty ? nil : $0 },
        wakeDisplay: { self.woken += 1 }, hasScreen: { self.clock >= self.screenAfter },
        lockScreen: { self.locked != false && self.comesAfter.map { self.clock >= $0 } == true ? self.front : nil },
        isSaving: { self.isSaving },
        press: { self.press($0, $1) }, lock: { if self.locks { self.locked = true } },
        wait: { await self.wait($0) })

    private func read(_ mayAsk: Bool) async throws -> String? {
        reads.append(mayAsk)
        if unreadable { throw ToolError.failed("not allowed") }
        return saved
    }
    private func listen() async -> Bool {
        listened += 1
        let answer = isOwner
        await Task.yield()
        return answer
    }
    private func isRight(_ password: String) async -> Unlock.Check { check ?? (password == Self.right ? .right : .wrong) }
    private func wait(_ time: Duration) async {
        clock += time / .seconds(1)
        whileWaiting?(clock)
        await Task.yield()
    }

    private func press(_ key: Unlock.Key, _ to: pid_t) {
        guard to == Self.pid, locked != false else { return leaked.append(key) }
        keys.append(key)
        switch key {
        case .escape: isSaving = false
        case .enter:
            entered += 1
            if field == Self.right, opens { locked = false } else { wrong += 1 }
        case .clear: field = ""
        default: field += key.text
        }
        beforeKey?(keys.count)   // before the next one
    }
}

@MainActor @Test func theRightPasswordOpensALockedMac() async {
    let mac = PretendLockScreen()
    mac.screenAfter = 1.5   // the display was asleep
    #expect(mac.unlock.isOn && mac.unlock.isLocked)
    #expect(await mac.unlock.unlock() == nil)
    #expect(mac.locked == false && mac.woken == 1 && mac.entered == 1 && mac.wrong == 0 && mac.leaked.isEmpty)
    #expect(mac.keys.map(\.text).joined() == PretendLockScreen.right + "\r" && mac.keys.last == .enter)
    #expect(mac.reads == [false])   // nobody is there to answer a question from macOS
    // An unlocked Mac is left alone.
    #expect(await mac.unlock.unlock() == nil)
    #expect(mac.reads.count == 1 && mac.entered == 1)
}

@MainActor @Test func theLockScreenLightsUpWhileTheyAreStillTalking() async {
    let mac = PretendLockScreen()
    mac.screenAfter = 1.5
    mac.unlock.wake()
    #expect(await AppControl.waitUntil(2) { mac.clock > 2 })
    #expect(mac.keys.isEmpty && mac.reads.isEmpty && mac.locked == true)   // lighting it up is all that a name does
    let asked = mac.clock
    #expect(await mac.unlock.unlock() == nil && mac.locked == false && mac.entered == 1)
    #expect(mac.clock == asked, "nothing left to wait for")
    // Dark again by the time they ask, or locked again since: it waits as usual.
    for isDark in [true, false] {
        mac.locked = true
        mac.field = ""
        mac.unlock.wake()
        #expect(await AppControl.waitUntil(2) { mac.clock > asked + 0.6 })
        if isDark { mac.screenAfter = mac.clock + 1 } else { mac.unlock.signedIn() }
        let before = mac.clock
        #expect(await mac.unlock.unlock() == nil && mac.locked == false && mac.wrong == 0)
        #expect(mac.clock >= before + (isDark ? 1.7 : 0.7) - 0.01)
    }
}

@MainActor @Test func nothingIsTypedUnlessAllIsWell() async {
    func outcome(_ change: (PretendLockScreen) -> Void) async -> (String?, PretendLockScreen) {
        let mac = PretendLockScreen()
        change(mac)
        return (await mac.unlock.unlock(), mac)
    }
    let cases: [(String, (PretendLockScreen) -> Void)] = [
        (Unlock.notSetUp, { $0.saved = nil }), (Unlock.notSetUp, { $0.saved = "" }), (Unlock.unreadable, { $0.unreadable = true }), (Unlock.mayNotType, { $0.mayType = false }),
        (Unlock.cantCheck, { $0.check = .unknown }), (Unlock.changed, { $0.saved = "the one before" }),
        (Unlock.noLockScreen, { $0.comesAfter = nil }), (Unlock.noLockScreen, { $0.front = nil }), (Unlock.interrupted, { $0.locked = nil }),
    ]
    for (why, change) in cases {
        let (told, mac) = await outcome(change)
        #expect(told == why && mac.keys.isEmpty && mac.leaked.isEmpty && mac.locked != false, "\(why)")
        // A password that is wrong goes; one that couldn't be checked stays.
        #expect(mac.unlock.isOn == (mac.saved != nil) && (mac.saved == nil) == [Unlock.notSetUp, Unlock.changed].contains(why) || mac.saved == "", "\(why)")
    }
}

@MainActor @Test func thePasswordNeverReachesAnotherApp() async {
    // Something else comes up in front, or the Mac is unlocked by hand, after each of the keys in turn.
    let count = Unlock.Key.typing(PretendLockScreen.right).count
    for stopAt in 1...count {
        let mac = PretendLockScreen()
        mac.beforeKey = { if $0 == stopAt { mac.front = 1234 } }
        #expect(await mac.unlock.unlock() == Unlock.interrupted)
        #expect(mac.keys.count == stopAt && mac.entered == 0 && mac.leaked.isEmpty)

        let owner = PretendLockScreen()
        owner.beforeKey = { if $0 == stopAt { owner.locked = false } }
        #expect(await owner.unlock.unlock() == nil)
        #expect(owner.keys.count == stopAt && owner.entered == 0 && owner.leaked.isEmpty)

        let unsure = PretendLockScreen()
        unsure.beforeKey = { if $0 == stopAt { unsure.locked = nil } }
        #expect(await unsure.unlock.unlock() == Unlock.interrupted)
        #expect(unsure.keys.count == stopAt && unsure.entered == 0)
    }
    // The owner was quicker, before anything was typed.
    let quick = PretendLockScreen()
    quick.whileWaiting = { if $0 > 0.5 { quick.locked = false } }
    #expect(await quick.unlock.unlock() == nil && quick.keys.isEmpty)
}

@MainActor @Test func leftoversInTheFieldAreClearedOnce() async {
    let mac = PretendLockScreen()
    mac.field = "a cat was here"
    #expect(await mac.unlock.unlock() == nil)
    #expect(mac.wrong == 1 && mac.entered == 2 && mac.leaked.isEmpty)
    // The screen saver has to go first, and only then.
    let saver = PretendLockScreen()
    saver.isSaving = true
    #expect(await saver.unlock.unlock() == nil)
    #expect(saver.keys.first == .escape && saver.entered == 1 && !mac.keys.contains(.escape))
}

@MainActor @Test func itGivesUpBeforeMacOSLocksTheOwnerOut() async {
    let mac = PretendLockScreen()
    mac.opens = false
    #expect(await mac.unlock.unlock() == Unlock.noEffect)
    #expect(await mac.unlock.unlock() == Unlock.noEffect)
    for _ in 1...5 { #expect(await mac.unlock.unlock() == Unlock.gaveUp) }
    #expect(mac.entered == 4 && mac.saved != nil)
    // One that was stopped after it was entered counts too.
    let stopped = PretendLockScreen()
    stopped.opens = false
    stopped.beforeKey = { _ in if stopped.entered > 0 { stopped.unlock.stop() } }
    for _ in 1...4 { #expect(await stopped.unlock.unlock() == Unlock.stopped); stopped.field = "" }
    #expect(await stopped.unlock.unlock() == Unlock.gaveUp)
    #expect(stopped.entered == 4)
    mac.unlock.signedIn()   // macOS says so when the user signs in
    (mac.opens, mac.field) = (true, "")
    #expect(await mac.unlock.unlock() == nil)
}

@MainActor @Test func askingTwiceTypesItOnce() async {
    let mac = PretendLockScreen(), unlock = mac.unlock
    async let first = unlock.unlock(), second = unlock.unlock(), third = unlock.unlock()
    #expect(await [first, second, third] == [nil, nil, nil])
    #expect(mac.entered == 1 && mac.reads.count == 1)
}

@MainActor @Test func stopEndsIt() async {
    let mac = PretendLockScreen()
    mac.whileWaiting = { if $0 > 0.3 { mac.unlock.stop() } }
    #expect(await mac.unlock.unlock() == Unlock.stopped)
    #expect(mac.keys.isEmpty && mac.locked == true)
    mac.whileWaiting = nil
    #expect(await mac.unlock.unlock() == nil)   // and it can be asked again
}

@MainActor @Test func onlyTheRightPasswordIsKept() async throws {
    let mac = PretendLockScreen(), unlock = mac.unlock
    mac.saved = nil
    try await unlock.save("")
    #expect(!unlock.isOn)
    for (password, check) in [("wrong", nil), (PretendLockScreen.right + " ", nil), (PretendLockScreen.right, Unlock.Check.unknown)] {
        mac.check = check
        await #expect(throws: ToolError.self) { try await unlock.save(password) }
        #expect(!unlock.isOn && mac.saved == nil)
    }
    mac.check = nil
    try await unlock.save(PretendLockScreen.right)
    #expect(unlock.isOn && mac.saved == PretendLockScreen.right && mac.keys.isEmpty)
    // Trying it out: macOS may ask before the Mac is locked, not after.
    mac.locked = false
    #expect(await unlock.tryOut() == nil)
    #expect(mac.reads == [true, false] && mac.locked == false && mac.entered == 1)
    // What can't work is found out before the Mac is locked.
    mac.mayType = false
    #expect(await unlock.tryOut() == Unlock.mayNotType && mac.locked == false)
    (mac.mayType, mac.unreadable) = (true, true)
    #expect(await unlock.tryOut() == Unlock.unreadable && mac.locked == false)
    mac.unreadable = false
    try await unlock.save("")
    #expect(!unlock.isOn && mac.saved == nil)
    #expect(await unlock.tryOut() == Unlock.notSetUp && mac.locked == false)
}

@MainActor @Test func aKeychainThatRefusesIsNoticed() async throws {
    // Nothing gets saved: it says so, and stays off.
    let mac = PretendLockScreen(), unlock = mac.unlock
    try await unlock.save("")
    mac.keepsIt = true
    let refused = await #expect(throws: ToolError.self) { try await unlock.save(PretendLockScreen.right) }
    #expect(refused?.message == "Couldn't save it. The keychain said no." && !unlock.isOn && mac.saved == nil)
    // An old password that can't be removed is still never typed, however often it is asked.
    let old = PretendLockScreen()
    (old.saved, old.keepsIt) = ("the one before", true)
    for _ in 1...3 { #expect(await old.unlock.unlock() == Unlock.changed) }
    #expect(old.unlock.isOn && old.keys.isEmpty && old.locked == true)
    await #expect(throws: ToolError.self) { try await old.unlock.save("") }
    #expect(old.unlock.isOn)   // the button to remove it stays
}

@MainActor @Test func aMacThatWontLockIsNotTypedOn() async {
    let mac = PretendLockScreen()
    (mac.locked, mac.locks) = (false, false)
    #expect(await mac.unlock.tryOut() == "macOS didn't lock the screen, so there was nothing to try.")
    #expect(mac.keys.isEmpty && mac.leaked.isEmpty && mac.reads == [true])
}

@MainActor @Test func aClosedLidIsNoObstacle() async {
    let mac = PretendLockScreen()
    mac.screenAfter = .infinity   // there is no display at all, but the lock screen is there
    #expect(await mac.unlock.unlock() == nil)
    #expect(mac.locked == false && mac.entered == 1 && mac.leaked.isEmpty)
}

@MainActor @Test func aNewPasswordGetsNewTries() async throws {
    let mac = PretendLockScreen()
    mac.opens = false
    for _ in 1...2 { #expect(await mac.unlock.unlock() == Unlock.noEffect) }
    #expect(await mac.unlock.unlock() == Unlock.gaveUp)
    // One that macOS turns down doesn't.
    await #expect(throws: ToolError.self) { try await mac.unlock.save("a guess") }
    #expect(await mac.unlock.unlock() == Unlock.gaveUp && mac.entered == 4)
    try await mac.unlock.save(PretendLockScreen.right)
    (mac.opens, mac.field) = (true, "")
    #expect(await mac.unlock.unlock() == nil && mac.entered == 5)
}

@MainActor @Test func aChangedVoiceNeedsThePasswordAgain() async throws {
    let mac = PretendLockScreen(), unlock = mac.unlock
    #expect(await unlock.mayUnlock([]) && unlock.refusal == Unlock.needsVoice)
    // Somebody recorded another voice, or a program changed the file. It isn't even listened to.
    for (now, saved) in [("theirs", "mine"), ("mine", nil), ("mine", "")] as [(String, String?)] {
        (mac.voice, mac.savedVoice, mac.listened) = (now, saved, 0)
        #expect(await !unlock.mayUnlock([]))
        #expect(mac.listened == 0 && !unlock.knowsVoice && unlock.refusal == Unlock.newVoice)
    }
    mac.voice = "mine, with other headphones"
    await #expect(throws: ToolError.self) { try await unlock.save("a guess") }
    #expect(await !unlock.mayUnlock([]))
    try await unlock.save(PretendLockScreen.right)
    #expect(await unlock.mayUnlock([]))
    try await unlock.save("")
    #expect(mac.savedVoice == nil && unlock.refusal == Unlock.notSetUp)
    #expect(await !unlock.mayUnlock([]))
}

@MainActor @Test func aVoiceThatIsntCertainGetsFiveTries() async {
    let mac = PretendLockScreen(), unlock = mac.unlock
    mac.isOwner = false
    (mac.locked, mac.listened) = (false, 0)
    for _ in 1...9 { #expect(await !unlock.mayUnlock([])) }   // while the Mac isn't locked there is nothing to get
    #expect(mac.listened == 9 && unlock.refusal == Unlock.needsVoice)
    (mac.locked, mac.listened) = (true, 0)
    let tries = (1...8).map { _ in Task { await unlock.mayUnlock([]) } }   // all at once
    for each in tries { #expect(await !each.value) }
    #expect(mac.listened == 5 && unlock.refusal == Unlock.gaveUp)
    mac.isOwner = true
    #expect(await !unlock.mayUnlock([]))   // not even the owner now
    unlock.signedIn()
    for _ in 1...9 { #expect(await unlock.mayUnlock([])) }   // being right costs nothing
}

@Test func onlyTheUsersOwnLockScreenCounts() {
    func locked(_ own: Bool?, _ console: Bool?, user: Int = 501, onConsole: Bool = true, signedIn: Bool = true) -> Bool? {
        var session: [String: Any] = ["kCGSSessionUserIDKey": user, "kCGSSessionOnConsoleKey": onConsole, "kCGSessionLoginDoneKey": signedIn]
        session["CGSSessionScreenIsLocked"] = own
        return UnlockHardware.isLocked(session: session, console: console, user: 501)
    }
    #expect(locked(true, true) == true && locked(nil, true) == true && locked(true, nil) == true)
    #expect(locked(nil, false) == false && locked(false, false) == false)
    #expect(locked(true, false) == nil && locked(false, true) == nil && locked(nil, nil) == nil)   // just locking, or unknown
    #expect(locked(true, true, user: 502) == nil && locked(true, true, onConsole: false) == nil && locked(true, true, signedIn: false) == nil)
    #expect(UnlockHardware.isLocked(session: nil, console: true, user: 501) == nil)
}

/// Reads this very Mac and changes nothing. Nil is fine: it may be somebody else's turn at it.
@MainActor @Test func theRealLockStateCanBeRead() {
    let isLocked = UnlockHardware.real.isLocked()
    #expect(isLocked == nil || isLocked == AwayCalls.isLocked())
    #expect(isLocked != nil || !AwayCalls.isLocked())   // away mode has to lock it then
}

@Test func onlyApplesLockScreenIsTrusted() throws {
    #expect(!UnlockHardware.isApples(getpid()) && !UnlockHardware.isApples(-1) && !UnlockHardware.isApples(1))   // this test, nothing, launchd
    let real = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.loginwindow").first)
    #expect(UnlockHardware.isApples(real.processIdentifier))
}

@Test func whatCountsAsAskingToUnlock() {
    let all = ["unlock", "Unlock.", "Unlock my Mac", "unlock my mac.", "Please unlock my MacBook Pro!", "Hey, can you unlock the computer for me?", "unlock this laptop please", "unlock the screen", "unlock my Mac again", "Unlock my Mac book.",
               "解锁", "解锁。", "解锁我的电脑", "请帮我解锁", "请帮我解锁这台电脑。", "把我的电脑解锁一下", "把 Mac 解锁", "解锁屏幕"]
    for text in all { #expect(Unlock.rest(of: text) == "", "\(text)") }
    let more = ["Unlock my Mac and open Notes": "open Notes", "unlock my mac, then check my email and tell me what's new.": "check my email and tell me what's new", "Unlock my Mac. Then open Safari": "open Safari", "Unlock my Mac. Open Notes.": "Open Notes", "Unlock my Mac please, and open Notes": "open Notes",
                "unlock and open Notes": "open Notes", "Unlock the computer; play some music": "play some music", "解锁我的电脑，然后打开备忘录": "打开备忘录", "把电脑解锁，打开 Safari": "打开 Safari", "解锁并打开备忘录": "打开备忘录", "解锁我的电脑。打开备忘录。": "打开备忘录。"]
    for (text, rest) in more { #expect(Unlock.rest(of: text) == rest, "\(text)") }
    let others = ["Don't unlock my Mac", "how do I unlock my Mac?", "unlock my phone", "unlock the door", "unlock this PDF", "unlock the note called Mac", "unlock my Mac in an hour", "unlocked", "unlock my macro", "unlock Mac's potential",
                  "lock my Mac", "open Notes and unlock my Mac", "I can't unlock my Mac", "Unlock my Macintosh emulator", "unlock my back", "unlock it", "解锁手机", "不要解锁我的电脑", "怎么解锁电脑", "锁定电脑", "解锁成就", "解锁 手机", ""]
    for text in others { #expect(Unlock.rest(of: text) == nil, "\(text)") }
}

/// A locked Mac can hardly be asked for anything else, so "unlock my back" is clear there.
@Test func aLockedMacKnowsWhatWasMeant() {
    func understood(_ text: String, _ anywhere: Bool) -> String? { Unlock.request(in: text, anywhere: anywhere).flatMap(Unlock.rest) }
    for (text, rest) in ["Unlock my back.": "", "unlock my Mac": "", "Please unlock my map": "", "Can you unlock my max for me?": "", "unlock it": "", "Unlock the lock screen": "", "unlock my mat and open Notes": "open Notes", "解锁我的电脑": "",
                         "Unlike my MacBook.": "", "unblock my Mac": "", "unlock my mags": "", "Jarvis, unlock.": "", "Jarvis, unlike...": "", "Jarvis, can you unlock my Mac?": "", "Jarvis, please unlock my back": "", "Jarvis, unlock my Mac and open Notes": "open Notes"] {
        for anywhere in [true, false] { #expect(understood(text, anywhere) == rest, "\(text)") }
    }
    // At the Mac itself other words may come around it. A phone is also asked for other things.
    for text in ["Hello? Unlock my MacBook.", "I'm back, unlock it", "Unlock my Mac I'm back", "open Notes and unlock my Mac", "Stop. Unlock my Mac"] {
        #expect(understood(text, true) == "" && understood(text, false) == nil, "\(text)")
    }
    #expect(understood("Unlike my Mac and open Notes", true) == "open Notes")
    for text in ["Unlike my Mac, my phone is fast", "Unlike my Mac and my iPad, it's new", "Tomorrow, unlock my Mac", "Never, unlock my Mac", "I unlock my Mac every day", "Jarvis can unlock my Mac", "You know, Jarvis can unlock my Mac"] { #expect(understood(text, false) == nil, "\(text)") }
    let others = ["It won't unlock.", "how do I unlock?", "unlucky", "I like my Mac", "Don't unlock my back", "how do I unlock my back?", "I can't unlock my Mac", "When I get home, unlock my Mac", "unlock my Mac in an hour", "unlock my Mac when I'm back", "if that's me, unlock it", "unlock my phone", "unlock my iPhone",
                  "unlock the door", "unlock this PDF", "unlock the note called Mac", "unlocked", "unlock my macro", "unlock Mac's potential", "Unlock my Macintosh emulator", "lock my Mac", "scroll down", "不要解锁我的电脑", ""]
    for text in others { for anywhere in [true, false] { #expect(Unlock.request(in: text, anywhere: anywhere) == nil, "\(text)") } }
}

@Test func longPasswordsAreTypedInWholeCharacters() {
    for password in ["a", " ", String(repeating: "x", count: 20), String(repeating: "x", count: 21), String(repeating: "🔑", count: 25), "x" + String(repeating: "🔑", count: 25), "é", "e\u{301}", "👩‍👩‍👧‍👦👩‍👩‍👧‍👦👩‍👩‍👧‍👦", "密码", "\"'\\$`"] {
        let keys = Unlock.Key.typing(password)
        #expect(Array(keys.map(\.text).joined().utf16) == Array(password.utf16), "\(password)")
        #expect(keys.allSatisfy { (1...20).contains($0.text.utf16.count) && $0.flags.isEmpty && !$0.text.unicodeScalars.contains("\u{FFFD}") }, "\(password)")
    }
    #expect(Unlock.Key.typing("").isEmpty)
}

extension SharedAgentTests {
    /// The very events that go to the lock screen, into a real macOS password field. Everything but the real lock screen itself.
    @MainActor @Test func aRealPasswordFieldTakesTheKeys() async throws {
        @MainActor final class Catcher: NSObject { var entered: [String] = []; @objc func enter(_ field: NSTextField) { entered.append(field.stringValue) } }
        let catcher = Catcher(), field = NSSecureTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 44), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(field)
        (field.target, field.action) = (catcher, #selector(Catcher.enter))
        for password in [PretendLockScreen.right, "a", " two  spaces ", String(repeating: "x", count: 45), "密码🔑é", "Shift⇧ABC!@#"] {
            field.stringValue = "left behind"
            #expect(window.makeFirstResponder(field))
            field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.count, length: 0)   // where whoever typed it left off
            let count = catcher.entered.count
            for key in [.clear] + Unlock.Key.typing(password) + [.enter] {
                let events = key.events
                #expect(events.count == 2)
                for event in events { window.sendEvent(try #require(NSEvent(cgEvent: event))) }
            }
            #expect(await AppControl.waitUntil(2) { catcher.entered.count > count })
            #expect(catcher.entered.last == password, "\(password.count) letters")
        }
        #expect(catcher.entered.count == 6)
    }

    @MainActor @Test func theKeychainKeepsAPassword() throws {
        let keychain = Keychain("test \(UUID().uuidString)", account: "nobody")
        defer { try? keychain.save("") }
        #expect(!keychain.exists)
        #expect(try keychain.read(mayAsk: false) == nil)
        for secret in ["pässword 🔑 ", "another"] {
            try keychain.save(secret)
            #expect(keychain.exists)
            #expect(try keychain.read(mayAsk: false) == secret)
        }
        try keychain.save("")
        try keychain.save("")   // removing nothing is fine
        #expect(!keychain.exists)
    }

    /// From the phone to the lock screen: only the owner's voice opens it, and only then is the rest done.
    @MainActor @Test func aPhoneUnlocksTheMacByVoice() async throws {
        let scene = try await PhoneScene(), session = scene.session, link = scene.link, phone = try scene.pair()
        let real = session.unlocker, mayUnlock = link.mayUnlock
        defer { (session.unlocker, link.mayUnlock) = (real, mayUnlock); scene.end() }
        var mac = PretendLockScreen(), isOwner = true, said = "", asked = 0
        link.hear = { _ in said }
        link.mayUnlock = { _ in asked += 1; return isOwner }
        let wav = Wave.encode([Float](repeating: 0.2, count: 16_000), rate: 16_000)
        func speak(_ text: String, _ language: String = "en") async throws -> String? {
            (said, mac, session.reply) = (text, PretendLockScreen(), nil)
            session.unlocker = mac.unlock
            let told = try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString, "Content-Type": "audio/wav", "X-Language": language], wav)
            #expect(told.status == 200 && told.json["status"] as? String == "accepted")
            #expect(await AppControl.waitUntil(5) { session.reply != nil })
            return session.reply
        }
        #expect(try await speak("Hey Jarvis, unlock my Mac.") == Unlock.done)
        #expect(mac.locked == false && asked == 1 && session.phase == .idle)
        #expect(scene.requests.last == "You: unlock my Mac")
        #expect(try await speak("Hey Jarvis, unlock my back.") == Unlock.done)   // misheard
        #expect(mac.locked == false && asked == 2)

        isOwner = false
        #expect(try await speak("Unlock my Mac and make a haiku") == Unlock.needsVoice)
        #expect(mac.locked == true && mac.keys.isEmpty && mac.reads.isEmpty && !scene.requests.contains { $0.hasSuffix("make a haiku") && !$0.contains("nlock") })

        // Typed words never do, whatever the voice before them was.
        isOwner = true
        (mac, session.reply) = (PretendLockScreen(), nil)
        session.unlocker = mac.unlock
        asked = 0
        #expect(try await scene.say("unlock my Mac", phone.token).status == 200)
        #expect(await AppControl.waitUntil(5) { session.reply != nil })
        #expect(session.reply == Unlock.needsVoice && mac.locked == true && mac.keys.isEmpty && asked == 0)

        // Nor does anyone at the locked Mac itself.
        session.reply = nil
        session.submit("unlock my Mac")
        #expect(await AppControl.waitUntil(5) { session.reply != nil })
        #expect(session.reply == Unlock.needsVoice && mac.locked == true && mac.keys.isEmpty)

        // Not even if the Mac is locked a moment after they asked, or a password turns up that this didn't know of.
        for change in [{ mac.locked = true }, { mac.saved = PretendLockScreen.right }] {
            mac = PretendLockScreen()
            mac.saved = nil
            session.unlocker = mac.unlock   // it is off
            mac.saved = PretendLockScreen.right
            mac.locked = false
            session.reply = nil
            session.submit("unlock my Mac")
            change()
            #expect(await AppControl.waitUntil(5) { session.reply != nil })
            #expect(mac.keys.isEmpty && mac.reads.isEmpty)
        }

        // "Stop" while the voice is still being looked at.
        (said, mac, session.reply) = ("unlock my Mac", PretendLockScreen(), nil)
        session.unlocker = mac.unlock
        link.mayUnlock = { _ in session.submit("stop", from: phone.id); return true }
        let told = try await scene.ask("POST", "/v1/say", phone.token, ["X-Request-ID": UUID().uuidString, "Content-Type": "audio/wav"], wav)
        #expect(told.json["status"] as? String == "stopped")
        try await Task.sleep(for: .milliseconds(200))
        #expect(mac.keys.isEmpty && mac.locked == true)

        // The password is nowhere to be found afterwards.
        #expect(!(session.transcript + [session.reply ?? ""]).contains { $0.contains(PretendLockScreen.right) })
    }

    @MainActor @Test func theRestIsDoneOnceTheMacIsUnlocked() async throws {
        let scene = try await PhoneScene(), session = scene.session, phone = try scene.pair(), real = session.unlocker
        defer { session.unlocker = real; scene.end() }
        let mac = PretendLockScreen()
        session.unlocker = mac.unlock
        session.submit("Unlock my Mac and make a haiku", from: phone.id, byOwner: true)
        #expect(session.phase == .acting("Unlocking") && session.statusLabel == "Unlocking")
        #expect(await AppControl.waitUntil(5) { scene.requests.contains("You: make a haiku") })
        #expect(mac.locked == false && scene.link.origin == phone.id && session.phase == .thinking)
        scene.claudeReplies("Rain on the window")
        #expect(await AppControl.waitUntil(5) { session.phase == .idle })

        // It fails: the rest would only go wrong on a locked Mac.
        let stuck = PretendLockScreen()
        (stuck.comesAfter, session.unlocker, session.reply) = (nil, stuck.unlock, nil)
        session.submit("unlock my Mac and make a limerick", from: phone.id, byOwner: true)
        #expect(await AppControl.waitUntil(5) { session.reply != nil })
        #expect(session.reply == Unlock.noLockScreen && session.phase == .idle && !scene.requests.contains("You: make a limerick"))

        // "Stop" while it is at it.
        let slow = PretendLockScreen()
        slow.whileWaiting = { if $0 > 0.3 { session.submit("stop", from: phone.id) } }
        (session.unlocker, session.reply) = (slow.unlock, nil)
        session.submit("unlock my Mac and make a sonnet", from: phone.id, byOwner: true)
        try await Task.sleep(for: .milliseconds(400))
        #expect(slow.keys.isEmpty && slow.locked == true && session.phase == .idle && !scene.requests.contains("You: make a sonnet"))

        // Or right away, before it began.
        let early = PretendLockScreen()
        (session.unlocker, session.reply) = (early.unlock, nil)
        session.submit("unlock my Mac and make a sonnet", from: phone.id, byOwner: true)
        session.submit("stop", from: phone.id)
        try await Task.sleep(for: .milliseconds(200))
        #expect(early.reads.isEmpty && early.locked == true && session.phase == .idle)

        // While Claude is at work, that goes on. While it waits for an answer, "unlock" can be the answer.
        let busy = PretendLockScreen()
        session.unlocker = busy.unlock
        session.phase = .thinking
        session.submit("unlock my Mac", from: phone.id, byOwner: true)
        #expect(await AppControl.waitUntil(5) { busy.locked == false })
        #expect(await AppControl.waitUntil(5) { session.reply == Unlock.done })
        #expect(session.phase == .thinking)
        session.phase = .idle
        async let answer = session.ask("Lock or unlock the layer?")
        #expect(await AppControl.waitUntil(5) { !session.isFree })
        session.submit("unlock")
        #expect(await answer == "unlock")
    }

    @MainActor @Test func unlockingSpeaksChineseToo() {
        for sentence in Unlock.sentences { #expect(Language.of(Language.zh.own(sentence), expecting: .zh) == .zh && Language.zh.own(sentence) != sentence, "\(sentence)") }
        #expect(Language.zh.own("Unlocking") == "正在解锁")
    }
}
