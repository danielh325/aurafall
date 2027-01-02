import AppKit
import IOKit.pwr_mgt
import OpenDirectory

/// Unlocks the Mac by typing its password on the lock screen, as macOS has no other way for an app to do it. It can't after a restart:
/// FileVault wants the password before any app runs.
///
/// The password is only ever in the keychain, and in memory while it is typed. It is never logged or shown, and Claude can neither see it nor ask for this.
@MainActor
final class Unlock: ObservableObject {
    static let shared = {
        let unlock = Unlock(.real)
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
            Task { @MainActor in unlock.signedIn(); PhoneLink.shared.faceID.reset() }
        }
        return unlock
    }()

    enum Check { case right, wrong, unknown }

    struct Key: Equatable {
        let code: CGKeyCode
        var text = "", flags: CGEventFlags = []

        // With their characters: a password field ignores them if there is only a key code.
        static let enter = Key(code: 36, text: "\r"), escape = Key(code: 53, text: "\u{1B}")
        /// ⌘⌫ empties the field, whatever somebody left in it.
        static let clear = Key(code: 51, text: "\u{7F}", flags: .maskCommand)

        /// An event takes up to 20 UTF-16 units, and half a character would be another password.
        static func typing(_ text: String) -> [Key] {
            text.unicodeScalars.reduce(into: [String]()) { parts, next in
                if let last = parts.last, last.utf16.count + next.utf16.count <= 20 { parts[parts.count - 1].unicodeScalars.append(next) } else { parts.append(String(next)) }
            }.map { Key(code: 49, text: $0) }
        }

        /// Down and up.
        var events: [CGEvent] {
            [true, false].compactMap { down in
                let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: code, keyDown: down)
                event?.flags = flags   // or a ⇧ held at the Mac would count
                let units = Array(text.utf16)
                if !units.isEmpty { event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
                return event
            }
        }
    }

    /// A password is saved, so the owner's voice can unlock the Mac.
    @Published private(set) var isOn: Bool
    private let mac: UnlockHardware
    private var work: Task<String?, Never>?
    private var light: Task<Bool, Never>?   // whether the lock screen is there and takes keys
    private var entries = 0   // times it was entered without opening the Mac, since someone last signed in
    private var refused = 0   // times a voice wasn't sure enough on the locked Mac, since then

    init(_ hardware: UnlockHardware) { (mac, isOn) = (hardware, hardware.isSaved()) }

    /// Also while it can't be told for sure.
    var isLocked: Bool { mac.isLocked() != false }

    // MARK: Whether it's the owner

    /// Whoever sounds a little like the owner mustn't get to try until it works.
    private static let maxRefused = 5

    /// Whether it is certain that the owner says this (16 kHz mono), in the voice that was there when the password was typed in.
    func mayUnlock(_ said: [Float]) async -> Bool {
        guard isOn, refused < Self.maxRefused, knowsVoice else { return false }
        refused += 1   // before it is known, or many at once would all get a try
        let isSure = await mac.isOwner(said)
        if isSure || !isLocked { refused = max(0, refused - 1) }
        return isSure
    }

    /// Whoever adds a voice needs the password too, as with a finger for Touch ID.
    var knowsVoice: Bool { mac.savedVoice() == mac.voice() }

    /// Why the Mac stays locked if it wasn't certain.
    var refusal: String { !isOn ? Self.notSetUp : refused >= Self.maxRefused ? Self.gaveUp : knowsVoice ? Self.needsVoice : Self.newVoice }

    // MARK: Unlocking

    private static let look = Duration.milliseconds(100), looks = 60, settles = Duration.milliseconds(700), beforeTry = Duration.seconds(3)
    /// macOS makes everyone wait after about five wrong ones, the owner too.
    private static let maxEntries = 4

    /// Whoever calls this has made sure that it is the owner who asks. Nil once the Mac is unlocked, else what to tell them.
    func unlock() async -> String? {
        if let work { return await work.value }   // one at a time, or the password is typed twice
        let new = Task { await attempt() }
        work = new
        defer { work = nil }
        return await new.value
    }

    func stop() {
        work?.cancel()
        light?.cancel()
        light = nil
    }
    func signedIn() { (entries, refused, light) = (0, 0, nil) }

    /// Lights up the lock screen until it takes keys, which is the longest part of unlocking. Started when the owner says its name, it is done by the time they have asked.
    func wake() {
        mac.wakeDisplay()
        guard light == nil else { return }
        light = Task {
            _ = await wait(until: { self.mac.hasScreen() })   // with the lid closed there may be none, and the lock screen is there all the same
            guard await wait(until: { self.mac.lockScreen() != nil || !self.isLocked }) else {
                light = nil   // the next one looks again
                return false
            }
            await mac.wait(Self.settles)
            return true
        }
    }

    private func attempt() async -> String? {
        guard isLocked else { signedIn(); return nil }
        guard entries < Self.maxEntries else { return Self.gaveUp }
        guard mac.mayType() else { return Self.mayNotType }
        if !mac.hasScreen() { light = nil }   // it went dark again
        wake()
        let password: String
        do {
            guard let saved = try await mac.password(false), !saved.isEmpty else { return Self.notSetUp }
            password = saved
        } catch {
            NSLog("Aurafall unlock: can't read the password: \((error as? ToolError)?.message ?? error.localizedDescription)")
            return Self.unreadable
        }
        switch await mac.check(password) {
        case .right: break
        case .unknown: return Self.cantCheck
        case .wrong:   // of no use any more, and trying it would only count against the user
            do { try mac.save("") } catch { NSLog("Aurafall unlock: can't remove the old password: \(error)") }
            isOn = mac.isSaved()
            return Self.changed
        }
        let isLit = await light?.value
        light = nil
        guard !Task.isCancelled else { return Self.stopped }
        guard isLit == true else { return Self.noLockScreen }
        if mac.isSaving(), mac.isLocked() == true, let screen = mac.lockScreen() {
            mac.press(.escape, screen)
            await mac.wait(Self.settles)
        }
        for again in [false, true] where entries < Self.maxEntries {
            guard isLocked else { return nil }
            guard !Task.isCancelled else { return Self.stopped }
            guard enter(password, clearing: again) else { return isLocked ? Self.interrupted : nil }
            entries += 1
            if await wait(until: { !self.isLocked }) { signedIn(); return nil }
            guard !Task.isCancelled else { return Self.stopped }
        }
        return Self.noEffect
    }

    /// Types it if the lock screen, and nothing else, gets every key. False if it had to stop.
    private func enter(_ password: String, clearing: Bool) -> Bool {
        guard let screen = mac.lockScreen() else { return false }
        for key in (clearing ? [.clear] : []) + Key.typing(password) + [.enter] {
            guard mac.isLocked() == true, mac.lockScreen() == screen else { return false }
            mac.press(key, screen)
        }
        return true
    }

    private func wait(until isTrue: @escaping () -> Bool) async -> Bool {
        for _ in 0..<Self.looks where !Task.isCancelled {
            if isTrue() { return true }
            await mac.wait(Self.look)
        }
        return isTrue()
    }

    // MARK: Setting it up

    /// Keeps the password, once macOS has said that it is the right one. An empty one removes it.
    func save(_ password: String) async throws {
        if !password.isEmpty {
            switch await mac.check(password) {
            case .right: break
            case .wrong: throw ToolError.failed("That isn't the password you sign in to this Mac with.")
            case .unknown: throw ToolError.failed(Self.cantCheck)
            }
        }
        defer { isOn = mac.isSaved() }
        do {
            try mac.saveVoice(password.isEmpty ? "" : mac.voice())
            try mac.save(password)
        } catch { throw ToolError.failed("Couldn't save it. \((error as? ToolError)?.message ?? error.localizedDescription)") }
        signedIn()
    }

    /// Locks the Mac and unlocks it again, with the user there to see it. Returns what went wrong, or nil.
    func tryOut() async -> String? {
        do { guard try await mac.password(true) != nil else { return Self.notSetUp } } catch { return Self.unreadable }   // macOS may ask now, but couldn't later
        guard mac.mayType() else { return Self.mayNotType }
        mac.lock()
        guard await wait(until: { self.mac.isLocked() == true }) else { return "macOS didn't lock the screen, so there was nothing to try." }
        await mac.wait(Self.beforeTry)
        return await unlock()
    }

    nonisolated static let done = "Your Mac is unlocked."
    nonisolated static let notSetUp = "I can't unlock your Mac yet. Save its password in Settings › My voice on your Mac first."
    nonisolated static let needsVoice = "I only unlock your Mac when I'm sure it's your voice. Say my name and “unlock my Mac” in one breath, and check that Settings › My voice isn't set to Everyone."
    /// Only said aloud, at the Mac: it isn't true any more once somebody can read it.
    nonisolated static let onlyUnlocks = "Your Mac is locked. Say my name and “unlock my Mac”."
    nonisolated static let newVoice = "Your recorded voice has changed, so I need your Mac's password once more. Type it in Settings › My voice on your Mac."
    nonisolated static let changed = "The saved password isn't right any more, so I removed it. Save the new one in Settings › My voice on your Mac."
    nonisolated static let unreadable = "macOS didn't let me read the saved password. On your Mac, click Try it in Settings › My voice and choose Always Allow. If your login keychain locks with the screen, turn that off in Keychain Access."
    nonisolated static let cantCheck = "macOS couldn't check the password just now, so I didn't use it. Try again in a moment."
    nonisolated static let mayNotType = "I'm not allowed to type on the lock screen. On your Mac, allow it in Settings › Permissions."
    nonisolated static let noLockScreen = "Your Mac's lock screen didn't show up, so I typed nothing. Try again in a moment."
    nonisolated static let interrupted = "Something else came up on your Mac's lock screen, so I stopped typing. Try again in a moment."
    nonisolated static let noEffect = "I typed the password, but your Mac stayed locked."
    nonisolated static let gaveUp = "Your Mac didn't unlock the last times, so I stopped trying. Sign in on it yourself first."
    nonisolated static let stopped = "Okay, I stopped. Your Mac is still locked."
    /// For the translations.
    nonisolated static let sentences = [done, notSetUp, needsVoice, newVoice, changed, unreadable, cantCheck, mayNotType, noLockScreen, interrupted, noEffect, gaveUp, stopped]

    // MARK: Asking for it

    /// "Unlock my Mac and open Notes" → "open Notes", and "" if that was all. Nil if it isn't about unlocking this Mac.
    nonisolated static func rest(of text: String) -> String? {
        let said = QuickRoute.core(text.trimmingCharacters(in: .whitespacesAndNewlines)), range = NSRange(said.startIndex..., in: said)
        for pattern in [english, chinese] {
            guard let match = pattern.firstMatch(in: said, range: range) else { continue }
            return Range(match.range(at: 1), in: said).map { said[$0].trimmingCharacters(in: .whitespaces) } ?? ""
        }
        return nil
    }
    nonisolated static func asks(_ text: String) -> Bool { rest(of: text) != nil }

    /// The same for a locked Mac, put the way `rest(of:)` knows it. "Unlock my back" can only mean the Mac there.
    /// `anywhere`: said at the Mac itself, which does nothing else while locked, so other words may come first. A phone is asked for all sorts of things.
    /// Not in a sentence that says no, asks, or is about later, as nobody may be near the Mac. Whose voice it is gets checked all the same.
    nonisolated static func request(in said: String, anywhere: Bool) -> String? {
        if asks(said) { return said }
        func has(_ pattern: String, _ text: Substring) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        var said = said
        if !anywhere {
            // A name may come first: "Jarvis, please unlock my Mac".
            if let name = said.range(of: #"^\s*[^\s,]+,\s*"#, options: .regularExpression), !has(doubt, said[name]), !has(later, said[name]) { said.removeSubrange(name) }
            said = QuickRoute.core(said.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let found = said.range(of: soundsLikeIt, options: [.regularExpression, .caseInsensitive]), anywhere || found.lowerBound == said.startIndex else { return nil }
        func ends(_ sentence: Character) -> Bool { ".!?".contains(sentence) }
        let before = said[..<found.lowerBound].split(omittingEmptySubsequences: false, whereSeparator: ends).last ?? "", after = said[found.upperBound...].prefix { !ends($0) }
        guard !has(doubt, before) else { return nil }
        let whole = "unlock my Mac" + said[found.upperBound...]
        // From a phone, "unlike my Mac, …" is something else.
        if asks(whole), anywhere || said[found].lowercased().hasPrefix("unlock") || !has(#"\w"#, said[found.upperBound...]) { return whole }
        return anywhere && !has(doubt, after) && !has(later, after) ? "unlock my Mac" : nil
    }
    private nonisolated static let soundsLikeIt = #"\bun(?:lock|like|block|luck)(?:\s+(?:(?:my|me|the|this|your|a)\s+)?(?:mac[\s-]?book(?:\s+(?:pro|air))?|computer|laptop|(?:lock\s+)?screen|it|yourself|mac[ks]?|max|maps?|mags?|mate?|match|mark|mask|math|mike|mic|make|neck|back|bag)\b(?![’'-])|(?=\s*(?:[.,!?…]|$)))"#
    private nonisolated static let doubt = #"\b(?:not|never|cannot|no one|nobody|stop|how|why|what|when|who|where|which|whether|if|did|does|should|before|after|until|unless|once)\b|n[’']t\b"#
    private nonisolated static let later = #"\b(?:in|at|later|soon|tomorrow|tonight|yet|next)\b"#

    private nonisolated static func pattern(_ text: String) -> NSRegularExpression { try! NSRegularExpression(pattern: text, options: [.caseInsensitive, .dotMatchesLineSeparators]) }
    private nonisolated static let english = pattern(#"^unlock(?:\s+(?:(?:my|the|this)\s+)?(?:mac[\s-]?book(?:\s+(?:pro|air))?|mack?|computer|laptop|screen))?(?:,?\s+(?:up|again|now|please|for\s+me))*(?:(?:[.!?,;]++\s*(?:(?:and\s+then|and|then)\s+)?|\s+(?:and\s+then|and|then)\s+)(\S.*)|[\s.!?]*)$"#)
    private nonisolated static let chinese = pattern(#"^(?:请|麻烦)?你?(?:帮我)?(?:解锁(?:一下)?(?:我的|这台)?\s*(?:mac|电脑|屏幕)?|把?(?:我的|这台)?\s*(?:mac|电脑|屏幕)\s*解锁(?:一下)?)(?:(?:[，,；;。.！!]++\s*(?:然后|并且|并|再)?|\s*(?:然后|并且|并|再))\s*(\S.*)|[\s。.！!]*)$"#)
}

/// Everything unlocking asks of the Mac, so tests can play the Mac.
struct UnlockHardware {
    /// Nil when it can't be told for sure, as in the moment of locking. Then nothing is typed.
    var isLocked: () -> Bool?
    var mayType: () -> Bool
    var isSaved: () -> Bool
    /// `mayAsk`: the user is there, so macOS may ask them to allow it.
    var password: (_ mayAsk: Bool) async throws -> String?
    var save: (String) throws -> Void
    var check: (String) async -> Unlock.Check
    /// Whether the owner says this, for certain.
    var isOwner: ([Float]) async -> Bool
    /// A fingerprint of the recorded voice as it is now, and the one from when the password was saved. An empty one removes that.
    var voice: () -> String, savedVoice: () -> String?, saveVoice: (String) throws -> Void
    var wakeDisplay: () -> Void
    var hasScreen: () -> Bool
    /// The lock screen's process, if it is the one in front.
    var lockScreen: () -> pid_t?
    /// Whether the screen saver covers it.
    var isSaving: () -> Bool
    var press: (Unlock.Key, pid_t) -> Void
    var lock: () -> Void
    var wait: (Duration) async -> Void
}

extension UnlockHardware {
    @MainActor static let real = {
        let keychain = Keychain("unlock", account: NSUserName()), voice = Keychain("unlock voice", account: NSUserName())
        return UnlockHardware(
            isLocked: isLocked, mayType: { Permissions.accessibility }, isSaved: { keychain.exists },
            password: { mayAsk in try await Task.detached { try keychain.read(mayAsk: mayAsk) }.value }, save: keychain.save,
            check: { password in await Task.detached { check(password) }.value },
            isOwner: { await VoiceCheck.shared.isSurelyOwner($0) }, voice: { VoiceCheck.shared.fingerprint },
            savedVoice: { try? voice.read(mayAsk: false) }, saveVoice: voice.save,
            wakeDisplay: {
                var id = IOPMAssertionID(0)
                IOPMAssertionDeclareUserActivity("Unlocking" as CFString, kIOPMUserActiveLocal, &id)
            },
            hasScreen: AwayCalls.hasScreen, lockScreen: lockScreen,
            isSaving: { !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ScreenSaver.Engine").isEmpty },
            press: { key, screen in key.events.forEach { $0.postToPid(screen) } },   // never to whatever is in front, which could be another app by then
            lock: AwayCalls.lock, wait: { try? await Task.sleep(for: $0) })
    }()

    static func isLocked() -> Bool? {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        let console = IORegistryEntryCreateCFProperty(root, "IOConsoleLocked" as CFString, nil, 0)?.takeRetainedValue() as? Bool
        return isLocked(session: CGSessionCopyCurrentDictionary() as? [String: Any], console: console, user: getuid())
    }

    /// Both places have to agree, and it has to be this user's own lock screen: after switching users, it is somebody else's.
    /// Some versions of macOS 27 leave the first one out.
    static func isLocked(session: [String: Any]?, console: Bool?, user: uid_t) -> Bool? {
        guard let session, session["kCGSSessionOnConsoleKey"] as? Bool == true, session["kCGSessionLoginDoneKey"] as? Bool == true,
              (session["kCGSSessionUserIDKey"] as? NSNumber)?.uint32Value == user else { return nil }
        let own = session["CGSSessionScreenIsLocked"] as? Bool
        guard let console else { return own }
        return own == nil || own == console ? console : nil
    }

    private static func lockScreen() -> pid_t? {
        guard let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == "com.apple.loginwindow", isApples(front.processIdentifier) else { return nil }
        return front.processIdentifier
    }

    /// Any app can call itself loginwindow, but only Apple can sign it.
    static func isApples(_ process: pid_t) -> Bool {
        var code: SecCode?, rule: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: process] as CFDictionary, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("anchor apple and identifier \"com.apple.loginwindow\"" as CFString, [], &rule) == errSecSuccess else { return false }
        return SecCodeCheckValidity(code, [], rule) == errSecSuccess
    }

    /// Asks macOS whether this is the user's password, without signing in.
    private static func check(_ password: String) -> Unlock.Check {
        do {
            let users = try ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeAuthentication))
            try users.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil).verifyPassword(password)
            return .right
        } catch {
            let error = error as NSError
            NSLog("Aurafall unlock: macOS didn't accept the password: \(error.domain) \(error.code)")
            return error.code == Int(kODErrorCredentialsInvalid.rawValue) ? .wrong : .unknown
        }
    }
}
