import AVFoundation
import Speech

/// Streaming dictation: live partials from Apple's SpeechAnalyzer go into the bar; as soon as the
/// microphone goes quiet the whole utterance is transcribed again by `Dictation` and Claude gets a head start.
/// Speaking while the agent works sends a follow-up so the user can redirect it.
@MainActor
final class Voice {
    static let shared = {
        let voice = Voice()
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
            Task { @MainActor in voice.screenWasLocked() }
        }
        return voice
    }()

    /// How long a pause ends the request: short for a complete instant command, long when the sentence is clearly unfinished.
    static func pause(after text: String, instant: Bool) -> TimeInterval {
        if let body = QuickRoute.dictation(text) {
            if body.isEmpty { return unfinishedPause }
            if instant { return soundsWhole(String(body)) ? 0.45 : unfinishedPause }
        }
        if instant, !text.hasSuffix(",") { return 0.35 }
        return unfinishedEndings.contains(words(text).last ?? "") || isOnlyAddressed(text) ? unfinishedPause : usualPause
    }
    /// People stop this long after a whole sentence and then go on. Claude already works on what was said, so little of it is lost.
    private static let usualPause: TimeInterval = 1.1
    /// "Ask ChatGPT…", "Tell Claude Code…", "commit it with the message…": what to say to them is still to come. A last "to" is often heard as "2".
    private static func isOnlyAddressed(_ text: String) -> Bool {
        QuickRoute.core(text).range(of: #"(?:^|\b(?:and|then)\s+)(?:ask|tell|message|text|email|have)\s+(?:claude\s+code|\w+|\w+(?:\s+\w+)?\s+(?:too|two|2))$|\bwith\s+the\s+message$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    private static let unfinishedPause: TimeInterval = 1.8
    /// Whether a phone may take a pause after these words for the end. It hears only how loud somebody is, so it asks. Phones wait less than the Mac, so more counts as unfinished.
    static func soundsWhole(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = words(text).last else { return true }   // a noise
        if text.hasSuffix(",") || text.hasSuffix("，") || text.hasSuffix("、") || text.hasSuffix("…") || text.hasSuffix("...") || text.hasSuffix("-") || text.hasSuffix("—") { return false }
        if LanguageGuess.isChinese(last) { return !unfinishedChinese.contains { last.hasSuffix($0) } }
        return pause(after: text, instant: false) < unfinishedPause && !["also", "plus", "when", "while", "until", "before", "after", "than", "your", "their", "our", "his", "every", "each", "is", "are", "like", "which", "where", "please"].contains(last)
    }
    private static let unfinishedChinese = ["然后", "还有", "而且", "因为", "所以", "但是", "如果", "或者", "以及", "跟", "和", "把", "给", "帮我", "的话", "就是", "那个", "这个", "嗯", "呃", "接着", "再"]
    /// How often to look at whose voice it is while someone keeps talking.
    private static let earEvery: TimeInterval = 0.4
    /// What is said this soon after a request that ended while others were talking is the rest of their sentence.
    private static let breath: TimeInterval = 1
    /// How long it has to be quiet for each look at the words. The first gives Claude a head start, but can miss a soft last letter
    /// ("tests" → "test"); the second is what counts.
    static let looks: [TimeInterval] = [0.1, 0.25]
    /// Where it is never quiet, live text that has stopped changing for this long ends the request.
    private static let noisyPause: TimeInterval = 2.5
    /// Real speech has live text by now; without any it was only a noise.
    private static let noWordsLimit: TimeInterval = 2

    /// So much of a sentence often shows where it is going; if not yet, Claude gets to see it again with a few more words. Each time costs a model call.
    /// Chinese has no spaces to count by, so there Claude waits for the first pause.
    private static let enoughWords = 6, moreWords = 3, mostBeginnings = 3

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }
    /// Chinese has no spaces, so there each character counts as a word.
    static func wordsOrCharacters(_ text: String) -> [String] { words(text).flatMap { LanguageGuess.isChinese($0) ? $0.map(String.init) : [$0] } }
    private static let unfinishedEndings: Set<String> = ["um", "uh", "er", "hmm", "and", "or", "but", "then", "so", "because", "the", "a", "an", "my", "to", "for", "of", "from", "with", "into", "about", "if", "whether", "called", "named", "saying"]

    private var engine: AVAudioEngine?
    private var deviceChange: NSObjectProtocol?
    let tap = AudioTap()
    private var partials: PartialRecognizer?
    private var utterance = 0   // bumped per utterance so a finished recognizer's late results are ignored
    private var follower: Task<Void, Never>?   // waits for the end of the current request
    private var liveText = "", liveTextChanged = Date()
    /// What the request says so far, if that is Mandarin. The live text is only ever English, so then it means nothing.
    private var mandarin: String?
    /// What was said in one breath with its name. The live recognizer only gets to it afterwards.
    private var saidWithName = ""
    private var begun = (utterance: 0, times: 0, words: 0)   // how much of the current request Claude was given while it was being said

    private var standby: Task<Void, Never>?   // keeps the microphone on for "Hi Jarvis"
    private var isForName = false             // the microphone was opened to wait for its name
    private var farWords = 0                  // how much of the live text was said by others in the room
    private var ear = OwnWords()              // whose the current request is
    /// When the button or its name opened the microphone, until something was said. Only that is certain to be meant for it: later it may just overhear a conversation.
    private var openedAt: Date?
    private static let calledFor: TimeInterval = 15
    private var othersGoOnAt = Date.distantPast   // when a request last ended while others were talking

    /// Remain quiet during dictation, including the pause before the final words are submitted.
    var hasVoiceInProgress: Bool { follower != nil || tap.quietTime < 0.7 }

    func toggle() {
        if Session.shared.micOn { stop() } else { Task { await start() } }
    }

    func start() async {
        LiveGuide.shared.cancel()
        let session = Session.shared
        Speaker.shared.stop()   // turning the mic on means the user wants to talk
        guard await Self.requestAuthorization() else {
            session.reply = "Voice needs Microphone and Speech Recognition access in System Settings › Privacy & Security."
            return
        }
        guard await prepare() else {
            session.reply = "Speech recognition isn't available right now."
            return
        }
        do {
            try openMicrophone()
            session.micOn = true
            openedAt = Date()
        } catch {
            session.reply = "Couldn't start the microphone: \((error as? ToolError)?.message ?? error.localizedDescription)"
        }
    }

    func openMicrophone(forName: Bool = false) throws {
        closeMicrophone()
        (isForName, openedClosed) = (forName, AwayCalls.lidClosed())
        Microphone.savePower(forName)
        Microphone.letMacSleep(forName && Self.mayMacSleep())
        let engine = AVAudioEngine()   // a used one keeps the last device's format, which crashes with another device
        let input = engine.inputNode, own = forName ? Microphone.builtInInsteadOfBluetooth() : nil
        if let own { try input.auAudioUnit.setDeviceID(own) }
        guard input.outputFormat(forBus: 0).sampleRate > 0 else { throw ToolError.failed("no microphone is connected") }
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [tap] buffer, when in
            tap.ingest(buffer, at: when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) : nil)
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
        VoiceCheck.shared.microphone = Microphone.name(of: own)
        // macOS stops the microphone whenever a sound device changes, such as AirPods connecting.
        deviceChange = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
            Task { @MainActor in await Voice.shared.reopenMicrophone() }
        }
    }

    /// Whether the lid was closed then: that decides which microphone waits for its name.
    private var openedClosed = false

    private func closeMicrophone() {
        if let deviceChange { NotificationCenter.default.removeObserver(deviceChange) }
        engine?.stop()
        (engine, deviceChange) = (nil, nil)
    }

    private func reopenMicrophone() async {
        try? await Task.sleep(for: Speaker.deviceSettles)
        guard let engine, !engine.isRunning else { return }
        tap.talkOver.forget()
        do { try openMicrophone(forName: isForName) } catch {
            guard Session.shared.micOn else { return closeMicrophone() }   // the standby task tries again
            stop()
            Session.shared.reply = "The microphone stopped: \((error as? ToolError)?.message ?? error.localizedDescription)"
        }
    }

    /// Everything but the microphone itself.
    func prepare() async -> Bool {
        guard let recognizer = await makePartials() else { return false }
        Task { await Dictation.shared.load() }
        follower?.cancel()   // it may have been waiting for its name
        follower = nil
        partials = recognizer
        tap.onVoice = { Task { @MainActor in Voice.shared.follow() } }
        tap.reset(sink: recognizer)
        return true
    }

    /// While Aurafall talks, what the microphone hears is no request, so it never answers itself.
    /// `reply`: what it says, if its sound is known to `tap.talkOver`. Then talking over it stops it.
    func setMuted(_ muted: Bool, saying reply: String? = nil) {
        // In standby the wake microphone must already be active. An interruption alone never opens a conversation.
        let canBeHeard = Session.shared.micOn || isForName && engine != nil && reply != Self.farewell
        (self.reply, interruption, replies) = (canBeHeard ? reply : nil, .init(), replies + 1)
        pendingLook = false
        overlap = nil
        pauseTimeout?.cancel()
        lastLook?.cancel()
        resumeReply = nil
        clearUntil = .distantPast
        lastSample = -1
        if self.reply != nil {
            let current = replies
            tap.onTalkOver = { [weak self] in Task { @MainActor in
                guard let self, current == self.replies else { return }
                await self.talkedOver()
            } }
        }
        tap.setMuted(muted, overhearing: self.reply != nil)
    }
    private var reply: String?   // nil once somebody has talked over it
    /// More of the same reply is on its way.
    func replyGoesOn(_ whole: String) { if reply != nil { reply = whole } }
    var canBeTalkedOver: Bool { reply != nil }
    private var isLookingWhoTalks = false, hasTalkedOver = false, interruption = TalkOver.Interruption()

    private var replies = 0, pendingLook = false
    private var overlap: OwnWords?
    private static let commandStarts: Set<String> = [
        "make", "open", "close", "show", "find", "change", "send", "pause", "cancel", "skip", "actually", "instead"
    ]

    var pauseReply: () -> (() -> Void)? = { NaturalVoice.pauseForSpeech() }
    private var resumeReply: (() -> Void)?
    private var pauseTimeout: Task<Void, Never>?, lastLook: Task<Void, Never>?
    private var clearUntil = Date.distantPast
    private var lastSample = -1

    /// Silence is reversible. Taking a command still requires a separate voice
    /// check and the normal request pipeline. Never wait behind a previous read
    /// before pausing, and never leave audio paused if recognition stalls.
    func talkedOver() async {
        guard reply != nil, reply != Self.greeting else { return }
        let current = replies
        if tap.talkOver.hasClearSpeech {
            clearUntil = Date() + 0.65
            if Session.shared.micOn || VoiceCheck.shared.isOn && !Self.isScreenLocked() {
                if resumeReply == nil { resumeReply = pauseReply() }
                if resumeReply != nil {
                    pauseTimeout?.cancel()
                    pauseTimeout = Task {
                        try? await Task.sleep(for: .milliseconds(950))
                        guard !Task.isCancelled, current == replies, reply != nil else { return }
                        resumeReply?()
                        resumeReply = nil
                    }
                }
            }
        }
        // A short “stop” can end before the next voice-triggered callback.
        // Do one last read with the final consonant, even after silence.
        lastLook?.cancel()
        lastLook = Task {
            try? await Task.sleep(for: .milliseconds(390))
            guard !Task.isCancelled, current == replies, reply != nil else { return }
            lastLook = nil
            await checkInterruption()
        }
        await checkInterruption()
    }

    private func checkInterruption() async {
        pendingLook = true
        guard !isLookingWhoTalks else { return }
        isLookingWhoTalks = true
        defer { isLookingWhoTalks = false }
        while pendingLook, reply != nil {
            pendingLook = false
            let this = replies, begun = Date(), clear = begun < clearUntil
            // Reuse only the streaming speaker filter. The audio window moves,
            // so word and speaker decisions must be fresh on each look.
            let recent = tap.talkOver.recentWords(), end = recent.start + recent.sound.count
            guard !recent.sound.isEmpty, end > lastSample else { continue }
            lastSample = end
            let listener = OwnWords(following: overlap)
            overlap = listener
            let heard = await listener.interruption(in: recent.sound, at: recent.start)
            guard this == replies, let reply else { continue }
            guard let text = heard.text.map(HeardNames.correct) else {
                interruption = .init()
                continue
            }
            let micOn = Session.shared.micOn, isStop = Session.shared.asksToStop(text)
            let rest = Self.name.rest(of: text)
            let isName = Self.name.isNamedGoodbye(text) || rest == "" || Self.name.isAlone(text) || rest != nil && !micOn
            // As elsewhere, anyone may explicitly say stop. Other words
            // still need to pass the configured speaker check.
            guard isStop || heard.matches else {
                // A later rejection supersedes a tentative match, including at
                // the end of playback when heardOut checks the last candidate.
                interruption = .init()
                continue
            }
            if !isStop && !isName {
                guard micOn || (clear && VoiceCheck.shared.isOn && !Self.isScreenLocked()) else { continue }
                let words = TalkOver.Interruption.meaningful(Self.wordsOrCharacters(text))
                let spoken = Self.wordsOrCharacters(reply)
                guard !words.isEmpty else {
                    interruption = .init()
                    continue
                }
                let verified = VoiceCheck.shared.isOn
                let distinct = TalkOver.Interruption.areTheirs(words, over: spoken)
                // A loud reply can dominate the microphone even when we recognize
                // the speaker. Several distinct words can confirm that voice early.
                guard clear || verified else { continue }
                let confident = clear && verified && words.count >= 2 ||
                    distinct && (words.count >= 2 || clear && verified && Self.commandStarts.contains(words[0]))
                guard confident || interruption.isReal(words, over: spoken, isStop: false,
                                                         isSure: verified || tap.talkOver.knowsTheRoom, begun: begun) else { continue }
            }
            // In standby, a verified interruption silences the reply only.
            if micOn || isName { letThemTalk() } else { self.reply = nil }
            Speaker.shared.stop()
            return
        }
    }
    private func letThemTalk() {
        (reply, hasTalkedOver) = (nil, true)
        tap.takeOver()
    }
    /// The reply is over. Somebody may have begun to talk in its last moment.
    func heardOut() async {
        let this = replies
        while isLookingWhoTalks && this == replies && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(15)) }
        guard this == replies, !Task.isCancelled else { return }
        if reply == Self.greeting {
            let text = await Dictation.shared.transcribe(tap.talkOver.words()) ?? ""
            guard this == replies, reply == Self.greeting else { return }
            holdsHi = !Self.withoutGreeting(text).isEmpty || tap.talkOver.endsInWords(Self.greetingGone)
            reply = nil
            return tap.takeOver()
        }
        if reply != nil, Session.shared.micOn, interruption.isLikely() { letThemTalk() }
    }

    func stop() {
        ear = OwnWords()
        greeting?.cancel()
        (wasGreeted, holdsHi) = (false, false)
        follower?.cancel()
        follower = nil
        Agent.shared.cancelEarly()
        closeMicrophone()
        utterance += 1
        partials?.cancel()
        partials = nil
        Agent.shared.opened = []
        (liveText, saidWithName) = ("", "")
        tap.reset(sink: nil)
        Session.shared.micOn = false
        openForName()
    }

    // MARK: "Hi Jarvis"

    static let greeting = "Hi!", farewell = "Bye!"
    /// Its own "Hi" may be in the recording of the first request, if somebody spoke at the same time or the speakers are slow.
    private var wasGreeted = false, holdsHi = false
    private static let greetAfter: TimeInterval = 0.5, greetingGone: TimeInterval = 0.25, stillTheName: TimeInterval = 0.3
    static func withoutGreeting(_ text: String) -> String {
        text.replacingOccurrences(of: #"^\s*((hi|hey|high|hello|hai|ha|ah|uh|oh)\b[\s,.!?]*)+"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// Says hi once whoever called it waits for that. If they go on talking, that is answer enough.
    private func greet(after nameEnded: Date) async {
        while tap.quietTime < Self.greetAfter {
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled, tap.lastLoud.timeIntervalSince(nameEnded) < Self.stillTheName else { return }
        }
        guard Session.shared.micOn, Session.shared.input.isEmpty, liveText.isEmpty else { return }
        wasGreeted = true
        Speaker.shared.greet()
    }
    private var greeting: Task<Void, Never>?

    private static var name: WakeName { WakeName(AppSettings.shared.wakeName) }

    /// Turns waiting for its name on or off, as the setting says.
    func updateStandby() {
        standby?.cancel()
        standby = nil
        guard AppSettings.shared.wakeByName else {
            if !Session.shared.micOn { follower?.cancel(); follower = nil; closeMicrophone() }
            return
        }
        standby = Task {
            guard await Self.requestAuthorization() else {
                Session.shared.reply = "To hear its name, \(AppName.current) needs Microphone and Speech Recognition access in System Settings › Privacy & Security."
                return
            }
            guard await Dictation.shared.load() else {
                Session.shared.reply = "Couldn't get the speech model, so \(AppName.current) can't listen for its name yet. Turn the setting off and on to try again."
                return
            }
            await makePartials()?.cancel()   // the first one takes a second or two, which "Hi Jarvis" shouldn't
            // Sleep, or having no microphone for a while, ends the recording without a word.
            while !Task.isCancelled {
                if engine?.isRunning != true || isForName && (AwayCalls.lidClosed() != openedClosed || Microphone.isShutIn()) { openForName() }
                if isForName { Microphone.letMacSleep(Self.mayMacSleep()) }
                try? await Task.sleep(for: .seconds(5), tolerance: .seconds(1))
            }
        }
    }

    private func openForName() {
        guard standby != nil, !Session.shared.micOn else { return }
        guard !Microphone.isShutIn() else { return closeMicrophone() }
        waitForName()
        do { try openMicrophone(forName: true) } catch { NSLog("Aurafall voice: can't wait for its name: \(error)") }
    }

    /// A sleeping Mac can't hear its name, so it stays awake for that, on battery until it is as low as chosen for Stay awake. The screen may turn off.
    static func mayMacSleep(_ power: (percent: Int?, charger: Bool) = AwayCalls.power()) -> Bool {
        !power.charger && (power.percent ?? 0) <= AppSettings.shared.awayBattery && !Session.shared.micOn && !Session.shared.isBusy
    }

    /// With nobody at the Mac, as with a closed lid, only the owner's own voice counts. Without one recorded, nobody's does.
    private static func mayBeCalled() -> Bool { !LiveGuide.shared.active && (!Away.isUserGone() || VoiceCheck.shared.isOn) }
    /// The owner has called it since they left, so they hear what it says.
    var isCalledWhileGone = false

    /// Everything but the microphone itself.
    func waitForName() { tap.onVoice = { Task { @MainActor in Voice.shared.follow() } } }

    /// Follows what is being said until there is a pause. It is only ever turned into text on this Mac, and forgotten unless the name is in it.
    /// If only some people count, what others say isn't even turned into text.
    private func listenForName() async {
        var lookedAt: Date?, nextLook = Date().addingTimeInterval(Self.nameLookEvery)   // when the voice looked at last had ended
        var givenUp = AudioTap.longPause, heardOwner = Date(), others: OwnWords?, othersSince = Date.distantPast
        let began = Date()
        var isMissed = false   // the owner called a locked Mac and wanted something else, or was misunderstood
        while !Task.isCancelled {
            if let lookedAt, tap.quietTime >= givenUp, tap.finishName(ifUnchanged: lookedAt) {
                follower = nil
                if isMissed, Self.isScreenLocked(), phoneAnswers < began { Speaker.shared.say(Unlock.onlyUnlocks, here: true) }   // or they would only see it do nothing
                return
            }
            try? await Task.sleep(for: .seconds(Self.untilNextLook(quiet: tap.quietTime, seen: lookedAt == tap.lastLoud, givenUp: givenUp, next: nextLook.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            let voiceStart = tap.lastStart, voiceEnd = tap.lastLoud
            let isPause = tap.quietTime >= Self.looks[1]
            guard isPause ? lookedAt != voiceEnd : Date() > nextLook else { continue }
            nextLook = Date().addingTimeInterval(Self.nameLookEvery)
            let isLocked = Self.isScreenLocked(), mayWake = Self.mayBeCalled() && (!isLocked || Session.shared.unlocker.isOn && VoiceCheck.shared.isOn)
            tap.keepLast(isLocked ? Self.unlockWindow : Self.nameWindow)
            guard isPause || !isLocked else { continue }   // there only the whole request counts
            // An in-progress read can be missing the final consonant even if
            // lastLoud doesn't advance. Always give the pause its own read.
            if isPause { lookedAt = voiceEnd }
            guard tap.hasHeardVoice else { continue }   // music, typing or a door
            // A slow read can leave two different speakers in the window.
            // Verify and transcribe the same turn. A locked Mac still needs
            // the entire "Hi Jarvis … unlock" sequence for verification.
            let check = VoiceCheck.shared, (start, window) = tap.window()
            let offset = isLocked ? 0 : AudioTap.latestOnset(AudioTap.levels(window))
            let heard = offset == 0 ? window : Array(window[offset...])
            let near = AudioTap.nearVoice(in: heard, latest: true)
            var who = mayWake ? await check.verdict(near.samples) : .someoneElse
            // The last words may be too few to tell. But after a longer pause somebody else may be speaking, for whom the owner's "Hey Jarvis" doesn't count.
            if isLocked, mayWake, who == .someoneElse, voiceStart < heardOwner { who = await check.verdict(heard) }
            if who.isObeyed { heardOwner = voiceEnd }
            guard !Task.isCancelled else { return }
            if isLocked, mayWake { Self.unlockLog.notice("Heard a voice: \(String(describing: who), privacy: .public)") }
            // A distant conversation may continue after the greeting. Read
            // the close phrase first so its trailing background isn't a command.
            let closeEnded = !isLocked && AudioTap.hasDistantTail(heard)
            let clips = closeEnded ? [near, (0, heard)] : isPause && near.start > AudioTap.onset ? [(0, heard), near] : [(0, heard)]
            for (start, samples) in who == .someoneElse ? [] : clips {
                let text = await Dictation.shared.transcribe(samples)
                guard !Task.isCancelled else { return }
                guard let text else { continue }
                if isLeaving(text, atPause: isPause) { return sayBye(text) }
                let isLocked = Self.isScreenLocked()   // also if it only just was
                // "Jarvis, unlock my Mac" is clear without a greeting too, but "Jarvis can unlock my Mac" is no request.
                guard let rest = Self.name.rest(of: text) ?? (isLocked && Self.name.isIn(text) ? Unlock.request(in: text, anywhere: false) : nil) else { continue }
                if isLocked {
                    let request = Unlock.request(in: rest, anywhere: true)
                    if who.isObeyed {
                        Session.shared.unlocker.wake()
                        isMissed = true
                    }
                    givenUp = rest.isEmpty ? Self.unlockWait : Self.unlockHint   // also if it can't tell who that was: "hi Jarvis" is short
                    Self.unlockLog.notice("Heard its name; asked to unlock: \(request != nil, privacy: .public), words after it: \(rest.split(separator: " ").count, privacy: .public)")
                    guard isPause, let request else { continue }
                    while tap.lastLoud == voiceEnd, tap.quietTime < Self.unlockPause { try? await Task.sleep(for: .milliseconds(30)) }
                    guard !Task.isCancelled else { return }
                    guard tap.lastLoud == voiceEnd else { break }   // "…and open Notes"
                    await unlock(request, samples)
                    guard !Task.isCancelled else { return }
                    follower = nil
                    _ = tap.takeSamples()
                    return
                }
                tap.drop(offset + start)   // also if it isn't sure who that was: "hi Jarvis" is short, and whatever is asked for then is looked at again
                return await wake(saying: rest, isTheirs: who.isObeyed)
            }
            // Retry a soft, isolated name once on the same recording. This
            // pass may wake or dismiss, never run a command or unlock the Mac.
            if isPause, !isLocked, mayWake, tap.lastLoud == voiceEnd,
               let part = AudioTap.nameRetry(in: heard),
               (part.start == 0 ? who : await check.verdict(Array(heard[part.start...]))).isObeyed,
               !Task.isCancelled, tap.lastLoud == voiceEnd,
               let retry = await Dictation.shared.transcribe(part.samples),
               !Task.isCancelled, tap.lastLoud == voiceEnd, !Self.isScreenLocked(), Self.mayBeCalled() {
                if Session.shared.isOpen && Self.name.isNamedGoodbye(retry) { return sayBye(retry) }
                if Self.name.rest(of: retry) == "" {
                    tap.drop(offset + part.start)   // measure proximity from the greeting alone
                    return await wake(saying: "")
                }
            }
            guard !Task.isCancelled else { return }
            // Don't let separation of an old turn delay the next speaker.
            if isPause, tap.lastLoud != voiceEnd { continue }
            // Somebody who counts may have said it at the same time as others said something.
            // Telling them apart is the most work of all, so it isn't done twice for the same words while others talk for hours.
            let isMixed = mayWake && !isLocked && check.isOn ? await check.mayBeMixed(heard) : false
            guard !Task.isCancelled else { return }
            if isPause, tap.lastLoud != voiceEnd { continue }
            // Now and then it starts anew, or it would get used to the others and miss changes to who counts.
            if Date().timeIntervalSince(othersSince) > Self.followsFor { (others, othersSince) = (nil, Date()) }
            let ear = OwnWords(following: others)
            if isMixed { others = ear }
            for share in isMixed ? await ear.pick(from: heard, at: start + offset).shares : [] {
                guard !Task.isCancelled else { return }
                if isPause, tap.lastLoud != voiceEnd { break }
                let text = await Dictation.shared.transcribe(share.sound) ?? ""
                guard !Task.isCancelled else { return }
                if isLeaving(text, atPause: isPause) { return sayBye(text) }
                if let rest = Self.name.rest(of: text), !Self.isScreenLocked() {
                    tap.drop(offset)
                    return await wake(saying: rest)
                }
            }
            nextLook = Date().addingTimeInterval(Self.nameLookEvery)   // or slow looks would follow each other without a break
            if isPause, who == .someoneElse, !isMixed, tap.lastLoud == voiceEnd { tap.keepLast(Self.nameOnset) }   // the owner may be the next to speak
        }
    }
    /// "Bye Jarvis" also puts away a bar that isn't listening. Without the name, "bye" could be the beginning of something else.
    private func isLeaving(_ text: String, atPause isPause: Bool) -> Bool {
        let bye = Self.name.bye(in: text)
        return (bye.isFirst || bye.isLast || isPause && Self.isGoodbye(text)) && Session.shared.isOpen && !Self.isScreenLocked()
    }
    /// While someone keeps talking: how often to look for the name, and how far back.
    private static let nameLookEvery: TimeInterval = 1.5, nameWindow: TimeInterval = 4, nameOnset: TimeInterval = 0.5
    /// How long the filter goes on from where it was while others talk.
    private static let followsFor: TimeInterval = 30
    /// How long nothing can happen that `listenForName` has to see: neither a pause, nor the next look, nor the end of listening.
    static func untilNextLook(quiet: TimeInterval, seen: Bool, givenUp: TimeInterval, next: TimeInterval) -> TimeInterval {
        let pause = looks[1]
        return max(0.03, seen ? min(pause, givenUp - quiet) : min(pause - quiet, next))
    }
    /// On a locked Mac the name and the request are looked at together. In between, the owner may wait for the screen to light up.
    private static let unlockWindow: TimeInterval = 10, unlockWait: TimeInterval = 5, unlockHint: TimeInterval = 2, unlockPause: TimeInterval = 0.7

    /// Nobody should be able to use a locked Mac by talking to it. It only listens for its owner asking to unlock it, if that is set up.
    /// Also while it can't be told, or a locked Mac might do what anyone asks.
    static var isScreenLocked = { UnlockHardware.isLocked() != false }   // tests also run while the Mac is locked

    /// When it last heard its name, also while it was listening already.
    private(set) var calledAt = Date.distantPast
    /// Until then a phone answers to the name that was just said, so this Mac doesn't as well.
    private var phoneAnswers = Date.distantPast
    private static let sameCall: TimeInterval = 4, makingOut: TimeInterval = 1.3, justSaid: TimeInterval = 1.5

    /// Whether the name that a phone has just heard was said to this Mac too. Then this one answers and the phone doesn't, or everything would be done twice.
    func isCalledToo() async -> Bool {
        let asked = Date()
        while AppSettings.shared.wakeByName, !Self.isScreenLocked(), Self.mayBeCalled() {
            if asked.timeIntervalSince(calledAt) < Self.sameCall { return true }
            // Somebody is or was just talking here, and it may still be making out what.
            guard follower != nil || tap.quietTime < Self.justSaid, Date().timeIntervalSince(asked) < Self.makingOut else { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        phoneAnswers = Date() + Self.justSaid
        return false
    }
    func heardItsName(at time: Date = Date()) { calledAt = time }

    /// A phone has heard its name and answers, which it always does before this Mac: whoever talks to a phone wants it there, also right next to the Mac.
    /// So nothing is answered here for the next moments, and if this Mac was quicker it gives the conversation up. What it is working on goes on.
    func phoneAnswered() {
        phoneAnswers = Date() + Self.sameCall
        greeting?.cancel()
        Speaker.shared.takeBackHi()
        guard Session.shared.micOn, !Self.isScreenLocked() else { return }
        stop()
        if Session.shared.isFree { BarController.shared.hide() }
    }

    /// Shows the bar and listens. `rest` is what was already said after the name; the recording goes on, so nothing is lost.
    /// `isTheirs`: somebody who counts said it, so it may be shown.
    private func wake(saying rest: String, isTheirs: Bool = false) async {
        let session = Session.shared
        guard Date() > phoneAnswers else {
            follower = nil
            _ = tap.takeSamples()
            return
        }
        heardItsName()
        isCalledWhileGone = Away.isUserGone()
        let nameEnded = tap.lastLoud
        let isDone = rest.isEmpty && (tap.quietTime >= Self.looks[1] || AudioTap.hasDistantTail(tap.samplesSoFar()))
        tap.followOnlyNear(VoiceCheck.shared.isOn ? 0.1 : 0.2)   // where others are known by their voice, the owner may mumble the rest
        if isDone, tap.lastLoud == nameEnded { _ = tap.takeSamples() }
        BarController.shared.reveal()
        let recognizer = await makePartials()
        guard !Task.isCancelled, !session.micOn else { recognizer?.cancel(); return }   // the button was quicker
        guard let recognizer else {
            session.reply = "Speech recognition isn't available right now."
            follower = nil
            _ = tap.takeSamples()   // so its name can be said again
            return
        }
        (follower, partials, liveText, liveTextChanged) = (nil, recognizer, rest, Date())
        saidWithName = rest
        if isTheirs, !rest.isEmpty { showRest(of: utterance, tap.samplesSoFar()) }
        tap.reset(sink: recognizer, keepSamples: true, catchesUp: !isDone)
        let greets = rest.isEmpty && Speaker.shared.answersToItsName
        session.isWordEnough = greets
        session.micOn = true
        openedAt = Date()
        Microphone.letMacSleep(false)   // the microphone stays the one opened for its name
        (wasGreeted, holdsHi) = (false, false)
        if greets { greeting = Task { await greet(after: nameEnded) } }
        if !isDone || tap.lastLoud != nameEnded { follow() }   // still talking, or again already
    }

    /// Shows what was said with the name at once, unless somebody else's words may be among it.
    private func showRest(of id: Int, _ recording: [Float]) {
        Task {
            if VoiceCheck.shared.isOn, await VoiceCheck.shared.mayBeMixed(recording) { return }
            guard id == utterance, Session.shared.micOn, Session.shared.input.isEmpty, !ear.isCut, !saidWithName.isEmpty else { return }
            Session.shared.input = saidWithName
        }
    }

    /// The live text of a request that began with its name. That may be misheard, and while the recognizer catches up it has fewer words than are known already.
    static func catchingUp(_ text: String, hadName: Bool, with known: String) -> String {
        guard !known.isEmpty else { return text }
        var text = text
        if !hadName {
            guard let first = words(known).first, let start = text.range(of: "\\b\(NSRegularExpression.escapedPattern(for: first))\\b", options: [.regularExpression, .caseInsensitive]) else { return known }
            text = String(text[start.lowerBound...])
        }
        return words(text).count < words(known).count ? known : text
    }

    /// Said again while it is already listening, its name isn't part of the request.
    private func withoutName(_ text: String) -> String {
        if AppSettings.shared.wakeByName, let rest = Self.name.rest(of: text) ?? Self.name.rest(ofChinese: text) ?? (Self.name.isAlone(text) ? "" : nil) {
            if saidWithName.isEmpty { heardItsName() }   // or it is still the same call
            return rest
        }
        return wasGreeted ? Self.withoutGreeting(text) : text
    }
    static func isGoodbye(_ text: String) -> Bool { QuickRoute.dictation(text) == nil && name.isGoodbye(text) }
    static func endsInGoodbye(_ text: String) -> Bool { QuickRoute.dictation(text) == nil && name.bye(in: text).isLast }

    /// Apple's new on-device SpeechTranscriber when its model is installed, else the older SFSpeechRecognizer.
    private func makePartials() async -> PartialRecognizer? {
        utterance += 1
        farWords = 0
        ear = OwnWords()
        mandarin = nil
        saidWithName = ""
        let id = utterance
        let onText: @Sendable (String) -> Void = { text in Task { @MainActor in Voice.shared.heard(text, utterance: id) } }
        let settings = AppSettings.shared
        let name = settings.wakeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let hints = settings.wakeByName ? ["Hi", "Hey", "Bye"].map { "\($0) \(name.isEmpty ? WakeName.standard : name)" } : []
        if let analyzer = await AnalyzerPartials.make(hints: hints, onText: onText) { return analyzer }
        return SFPartials(hints: hints, onText: onText)
    }

    /// Until then nothing is shown, and nothing is done ahead.
    private var isOwner: Bool { !VoiceCheck.shared.isOn || ear.isOwner }

    private func heard(_ words: String, utterance id: Int) {
        guard id == utterance, Session.shared.micOn else { return }
        let count = words.split(separator: " ").count
        if tap.isOnlyNear, follower == nil { farWords = count; return }
        let near = farWords == 0 ? words : words.split(separator: " ").dropFirst(farWords).joined(separator: " ")
        let corrected = HeardNames.correct(near)
        var text = withoutName(corrected)
        if !saidWithName.isEmpty { text = Self.catchingUp(text, hadName: text != corrected, with: saidWithName) }
        if AppSettings.shared.wakeByName, Self.words(text).isEmpty || Self.name.isBeginning(text) {   // only its name so far. Half of it must not stay behind as a request.
            if mandarin == nil { forgetLiveText() }   // the live text of Chinese is English nonsense
            if !Self.words(words).isEmpty { follow() }
            return
        }
        guard !Self.words(text).isEmpty || words.isEmpty else { return }   // a full stop
        guard follower != nil || tap.isAudible else { return }   // it finds a "yeah" in the noise of a silent room too
        let session = Session.shared
        if isOwner, !ear.isCut, mandarin == nil { session.input = text }
        if Self.isStopCommand(text), session.isWorking {
            session.input = ""
            session.stop()
            return
        }
        guard AppSettings.shared.voiceAutoSend, !text.isEmpty else { return }
        if Self.words(text) != Self.words(liveText) { liveTextChanged = Date() }
        liveText = text
        if !ear.isCut, mandarin == nil { openAhead(text) }
        follow()
    }

    /// Whether somebody goes on in Mandarin, although the live text shows nothing, or nothing new.
    private func goesOnInMandarin() async -> Bool {
        guard ChineseSpeech.shared.isListening, let heard = try? await ChineseSpeech.hear(tap.samplesSoFar()), let text = LanguageGuess.mandarin(heard, unlike: nil), !Self.sameWords(text, mandarin) else { return false }
        mandarin = text
        return true
    }

    private func follow() {
        guard follower == nil else { return }
        guard Session.shared.micOn else {
            guard AppSettings.shared.wakeByName else { return }
            tap.keepEverything()
            follower = Task { await listenForName() }
            return
        }
        guard AppSettings.shared.voiceAutoSend else { return }
        tap.keepEverything()
        follower = Task(priority: .userInitiated) { await followRequest() }
    }

    /// Goes by the microphone, not the live text, which arrives in lumps up to a second after the words.
    /// The pause itself is used to transcribe and to let Claude begin; talking again takes that back.
    private func followRequest() async {
        let session = Session.shared, began = Date()
        ear = OwnWords(isRest: began.timeIntervalSince(othersGoOnAt) < Self.breath,
                       request: session.confirmID == nil && !hasTalkedOver && !Away.isUserGone() && !Self.isScreenLocked())
        // Avoid re-tokenizing a long, unchanged transcript on every 15 ms tick.
        var lastPause: (text: String, instant: Bool, seconds: TimeInterval)?
        func pause(_ text: String, instant: Bool) -> TimeInterval {
            if let lastPause, lastPause.instant == instant, lastPause.text == text { return lastPause.seconds }
            let seconds = Self.pause(after: text, instant: instant)
            lastPause = (text, instant, seconds)
            return seconds
        }
        var isNameAlone = false
        var transcript: String?, isInstant = false, looked = 0, hasBegun = false, who = VoiceCheck.Verdict.off, nextEar = began + Self.earEvery, wentOnAt = Date.distantPast
        mandarin = nil
        func startOver() {
            (transcript, isInstant, looked, hasBegun, who) = (nil, false, 0, false, .off)
            goOnEarly()
        }
        while true {
            try? await Task.sleep(for: .milliseconds(15))
            guard !Task.isCancelled else { return }
            if tap.quietTime < Self.looks[0] {
                if looked > 0 { startOver() }
                let isSilent = liveText.isEmpty && mandarin == nil
                if isSilent ? Date().timeIntervalSince(began) > Self.noWordsLimit : Date().timeIntervalSince(max(liveTextChanged, wentOnAt)) > Self.noisyPause {
                    let goesOn = await goesOnInMandarin()
                    guard !Task.isCancelled else { return }
                    guard goesOn else { return isSilent ? ignoreNoise() : await endRequest(nil) }
                    wentOnAt = Date()
                }
                if VoiceCheck.shared.isOn, Date() > nextEar {
                    let wasOwner = isOwner, separated = await ear.pick(from: tap.samplesSoFar())
                    guard !Task.isCancelled else { return }
                    if separated.isOver {
                        // Reuse the verified speaker boundary. Filtering a
                        // longer window again can bring the next speaker back.
                        othersGoOnAt = Date()
                        return await endRequest(nil, separated: separated)
                    }
                    if isOwner, !ear.isCut, !wasOwner, !liveText.isEmpty, mandarin == nil {
                        session.input = liveText
                        openAhead(liveText)
                    }
                    if !isOwner || ear.isCut, wasOwner || session.input == saidWithName { session.input = "" }
                    nextEar = Date() + Self.earEvery
                }
                continue
            }
            if looked < Self.looks.count, tap.quietTime >= Self.looks[looked] {
                Performance.trace.emitEvent("SpeechPause")
                let voiceEnd = tap.lastLoud
                if !liveText.isEmpty, isOwner { Agent.shared.glanceAhead() }
                let said = tap.samplesSoFar()
                // On a short close request, the second pass may contain a
                // whole extra sentence from the room. Keep it out of the
                // transcript, including when it happens to be a command.
                let close = !VoiceCheck.shared.isOn && tap.isOnlyNear ? AudioTap.closeRequest(said) : nil
                let heard = await ear.words(in: close ?? said, isHasty: looked == 0)
                guard !Task.isCancelled else { return }
                guard tap.lastLoud == voiceEnd else { startOver(); continue }
                var text = heard.text.map { withoutName($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                isNameAlone = AppSettings.shared.wakeByName && heard.text.map { Self.name.isAlone($0) || Self.name.rest(ofChinese: $0) == "" } == true
                // Others in the room can turn "bye" or "scroll down" into something else, so a short one is also looked at on its own.
                who = heard.who
                let mayDismiss = AppSettings.shared.wakeByName && !ear.isCut && who.isObeyed
                var isolated: String?
                if close == nil, !ear.isCut, who != .someoneElse, tap.isOnlyNear, said.count < AudioTap.shortRequest, let all = text, !session.isInstant(all) {
                    isolated = await Dictation.shared.transcribe(AudioTap.nearVoice(in: said).samples)
                    if let isolated, session.isInstant(isolated) || Self.name.rest(of: isolated) == "" {
                        text = withoutName(isolated)
                    }
                }
                if ChineseSpeech.shared.isListening, let text, LanguageGuess.isChinese(text) {
                    mandarin = text
                    if isOwner, !ear.isCut { session.input = text }
                } else if text != nil { mandarin = nil }
                if looked == Self.looks.count - 1, mandarin == nil, mayDismiss,
                   !isInstant, !session.isInstant(text ?? ""), !Self.isGoodbye(text ?? ""), Self.words(text ?? "").count <= 3, tap.lastLoud == voiceEnd,
                   let clear = AudioTap.clearName(in: said) {
                    if Self.name.isNamedGoodbye(liveText) {
                        text = liveText
                    } else if let textNow = text, Self.name.confirmsQuietGoodbye([isolated, transcript], retry: textNow) {
                        text = "Bye"
                    } else if Self.name.needsNameCheck([text, isolated, transcript]),
                              Self.words(text ?? "").count <= 2,
                              let suffix = AudioTap.nameAfterFarewell(in: said),
                              let last = await Dictation.shared.transcribe(suffix),
                              Self.name.isNameAlone(last) {
                        text = "Bye"
                    } else if !Task.isCancelled, tap.lastLoud == voiceEnd, let retry = await Dictation.shared.transcribe(clear) {
                        if Self.name.isNamedGoodbye(retry) { text = retry }
                        else if Self.name.confirmsQuietGoodbye([text, isolated, transcript], retry: retry) { text = "Bye" }
                    }
                }
                guard !Task.isCancelled else { return }
                guard tap.lastLoud == voiceEnd else {   // they went on talking
                    startOver()
                    continue
                }
                // A direct farewell may be clearer in the isolated clip.
                // If the pause has already elapsed, no further read is needed.
                if mayDismiss, let text, Self.name.isNamedGoodbye(text),
                   tap.quietTime >= Self.looks[1], tap.lastLoud == voiceEnd {
                    session.input = ""
                    return sayBye(text)
                }
                // The full and isolated clips already agree. Once the final
                // pause has elapsed, avoid decoding this quiet name again.
                if looked == 0, !VoiceCheck.shared.isOn, mayDismiss, let text, let isolated,
                   Self.name.confirmsFusedGoodbye(text, retry: isolated),
                   tap.quietTime >= Self.looks[1], AudioTap.clearName(in: said) != nil,
                   tap.lastLoud == voiceEnd {
                    session.input = ""
                    return sayBye(text)
                }
                looked += 1
                // A later filtered pass can invalidate a provisional mixed transcript.
                if ear.isCut && text == nil {
                    if hasBegun { Agent.shared.cancelEarly() }
                    (transcript, isInstant, hasBegun) = (nil, false, false)
                }
                if let text, !Self.sameWords(text, transcript) || (text != transcript && QuickRoute.dictation(text) != nil) {
                    if hasBegun { Agent.shared.cancelEarly() }
                    // Without `Dictation` the live text may still be missing the last words, so it never counts as an instant command.
                    (transcript, isInstant, hasBegun) = (text, session.isInstant(text), false)
                    if Self.isStopCommand(text), session.isWorking {
                        session.input = ""
                        return session.stop()
                    }
                    if who.isObeyed { openAhead(text, atPause: true) }
                }
            }
            // A noise can be transcribed as "Okay.", so before Apple's recognizer has heard words too only a known command counts.
            let hasWords = !liveText.isEmpty || mandarin != nil
            if let transcript, who.isObeyed, !isInstant, !hasBegun, hasWords, pause(transcript, instant: false) < Self.unfinishedPause {
                hasBegun = true
                session.startEarly(transcript, note: note(on: transcript, live: liveText, by: who, ear))
            }
            guard looked == Self.looks.count else { continue }
            // A rejected speaker should not remain in the recording until
            // the owner speaks. Stop from anyone was already handled above.
            if who == .someoneElse, tap.quietTime >= Self.looks[1] {
                session.input = ""
                return await endRequest("", by: who)
            }
            // Of a mumbled short command, Apple's recognizer may get what the model didn't. With fewer words it may only be the beginning.
            if let said = transcript, mandarin == nil, !isInstant, who.isObeyed, !ear.isCut, liveText != said, QuickRoute.dictation(liveText) == nil, Self.words(liveText).count >= Self.words(said).count, session.isInstant(liveText) { (transcript, isInstant) = (liveText, true) }
            if let transcript, who != .someoneElse, Self.isGoodbye(transcript), !holdsHi {   // too short to be sure who it was, and harmless
                session.input = ""
                return sayBye(transcript)
            }
            if transcript == "" {   // only its name, or its own "Hi!"
                let nameEnded = tap.lastLoud
                _ = tap.takeSamples()
                ignoreNoise()
                if isNameAlone, who.isObeyed, Speaker.shared.answersToItsName { greeting = Task { await greet(after: nameEnded) } }   // it is awake already, but whoever calls it can't know that
                return
            }
            if isInstant || hasWords {
                if tap.quietTime >= pause(transcript ?? liveText, instant: isInstant) { return await endRequest(transcript, by: who) }
            } else if tap.quietTime > Self.noWordsLimit { return ignoreNoise() }
        }
    }

    /// Takes back what the live text has put in the bar. What the user typed there stays.
    private func forgetLiveText() {
        let session = Session.shared
        if !session.input.isEmpty, [liveText, mandarin, saidWithName].contains(session.input) { session.input = "" }
        (liveText, saidWithName) = ("", "")
    }

    private func ignoreNoise() {
        forgetLiveText()   // or it would count as words the next time there is a noise, and keep replies from being read out
        ear = OwnWords()
        follower = nil
        Agent.shared.opened = []
        Agent.shared.cancelEarly()
        tap.waitForVoice()
    }

    /// Opens the apps and sites a request starts with while the user is still saying the rest.
    /// `atPause`: the last word is complete, so "open Notes" will do; else something has to follow the name.
    private func openAhead(_ text: String, atPause: Bool = false) {
        guard isOwner, Session.shared.isFree, QuickRoute.dictation(text) == nil, !ReactionLog.shared.knowsBetter(text) else { return }
        open(QuickRoute.openings(in: text, soFar: atPause, appNamed: AppControl.installedName))
        if begun.utterance != utterance { begun = (utterance, 0, 0) }
        let words = Self.words(text).count
        guard !atPause, QuickRoute.looksUp(text), tap.quietTime < Self.looks[0], !ear.isCut, Agent.shared.opened.isEmpty, !Agent.shared.isThinkingAhead,
              begun.times < Self.mostBeginnings, words >= max(Self.enoughWords, begun.words + Self.moreWords),
              Self.pause(after: text, instant: false) < Self.unfinishedPause else { return }
        begun = (utterance, begun.times + 1, words)
        // The dots keep it from being taken for the whole request, should nothing more come.
        Session.shared.startEarly(text + "…", note: "[The user is still talking, so this is only the beginning. If it already shows which app or page they need first, open just that now, straight to the right page if you know its address. If not, reply ok.]")
        goOnEarly()
    }

    /// The user is still talking: what Claude wants to open first for the part it has may be opened, and nothing else done.
    private func goOnEarly() {
        Agent.shared.goOnEarly { [weak self, utterance] places in
            guard let self, self.utterance == utterance, isOwner, Session.shared.isFree else { return }
            open(places)
        }
    }

    private func open(_ places: [QuickRoute]) {
        let new = places.filter { !Agent.shared.opened.contains($0) }
        guard !new.isEmpty else { return }
        Agent.shared.opened += new
        Agent.shared.startOpening(new)
    }

    /// What Claude should know about it besides the words. The live text has everybody's.
    private func note(on text: String, live: String, by who: VoiceCheck.Verdict, _ ear: OwnWords) -> String? {
        if ChineseSpeech.shared.isListening, Language.of(text).isChinese { return [who.note, Chinese.noteForClaude].compactMap { $0 }.joined(separator: "\n\n") }
        if let speakers = who.note { return speakers }
        return ear.isCut ? nil : Self.other(live, than: text).map { "[A second speech recognizer heard: \"\($0)\". Either can be right in part.]" }
    }

    /// Apple's live text, if it says something else: each hears some of what the other misses. Half a sentence is only late.
    static func other(_ live: String, than transcript: String) -> String? {
        sameWords(live, transcript) || words(live).count * 2 < words(transcript).count || live.isEmpty ? nil : live
    }

    /// Whether two transcripts differ only in spacing, case or punctuation.
    static func sameWords(_ a: String, _ b: String?) -> Bool { b.map { words(a).joined() == words($0).joined() } ?? false }

    /// Sends the finished request and starts listening afresh. Without a transcript, Apple's final text is used.
    /// From someone else only "stop" counts: it is harmless and may be urgent.
    private func endRequest(_ transcript: String?, by who: VoiceCheck.Verdict = .off, separated: OwnWords.Heard? = nil) async {
        utterance += 1   // late results for this request must not count towards the next
        let during = lastSaid
        let session = Session.shared, finished = partials, samples = tap.takeSamples(), live = mandarin ?? liveText, withName = saidWithName, ear = ear, opened = Agent.shared.opened
        Agent.shared.opened = []
        self.ear = OwnWords()
        follower = nil
        (liveText, saidWithName) = ("", "")
        let listening = Task {
            let fresh = await makePartials()
            guard !Task.isCancelled, session.micOn else { fresh?.cancel(); return }   // the request was "stop" or "bye"
            partials = fresh
            tap.reset(sink: partials, keepSamples: true)
        }
        var text = transcript, who = who
        if let separated {
            finished?.cancel()
            who = separated.who
            text = await separated.words { await Dictation.shared.transcribe($0) } ?? ""
        } else if text != nil { finished?.cancel() } else {
            (text, who) = await ear.words(in: samples)
            // Live captions contain everyone. Never restore a discarded speaker
            // if the isolated recording could not be transcribed.
            if text == nil && !ear.isCut { text = await finished?.finish().map(HeardNames.correct) } else { finished?.cancel() }
        }
        let raw = text ?? (ear.isCut ? "" : live), isCalled = Self.name.rest(of: raw) != nil || Self.name.rest(ofChinese: raw) != nil || openedAt.map { during.lowerBound.timeIntervalSince($0) < Self.calledFor } == true
        let heard = withoutName(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard session.micOn else { listening.cancel(); return }
        if Self.isScreenLocked(), !session.asksToStop(heard) { listening.cancel(); return stop() }   // locked while they were talking
        if ear.isOwner || !VoiceCheck.shared.isOn || session.input == withName { session.input = "" }   // what others say never got there
        let isHush = hasTalkedOver && session.isFree && Self.onlyAsksForQuiet(heard)
        (hasTalkedOver, wasGreeted, holdsHi) = (false, false, false)
        let isIgnored = isHush || !who.isObeyed && !session.asksToStop(heard) && !(who == .unsure && Self.isGoodbye(heard))
        if isIgnored, !isHush, !heard.isEmpty { VoiceCheck.shared.turnedAway(who) }
        if heard.isEmpty || isIgnored { Agent.shared.cancelEarly() } else {
            let next = Agent.shared.opened   // they may already be saying something else
            var note = note(on: heard, live: live, by: who, ear)
            switch session.asksToStop(heard) ? .new : SaidOnce.shared.hears(heard, by: .mac, during: during) {
            case .copy(let ear, _):   // a phone was quicker
                Agent.shared.cancelEarly()
                PhoneLink.shared.isHeardHere(ear)
                return await listening.value
            case .more(let done): note = [note, SaidOnce.note(done)].compactMap { $0 }.joined(separator: "\n")
            case .new: break
            }
            SaidOnce.shared.did(heard, by: .mac, during: during)
            if who == .owner, !ear.isCut, !session.asksToStop(heard), session.confirmID == nil,
               !Self.isScreenLocked(), !Away.isUserGone(), !Unlock.asks(heard), !Self.isGoodbye(heard) {
                VoiceCheck.shared.accept(ear.observation)
            }
            Agent.shared.opened = opened
            openedAt = nil
            TimingLog.shared.spoke(until: during.upperBound)
            session.submit(heard, note: note, isSpokenHere: true, isCalled: isCalled)
            if session.micOn, !session.asksToStop(heard) { session.showHeard(heard) }   // not after "bye"
            Agent.shared.opened = next
        }
        await listening.value
    }

    /// When what was just said began and ended.
    private var lastSaid: ClosedRange<Date> { let end = tap.lastLoud; return min(tap.lastStart, end)...end }

    /// Whoever said it into a phone's conversation too only hears one "bye".
    private func sayBye(_ text: String) {
        let during = lastSaid, isCopy = if case .copy = SaidOnce.shared.hears(text, by: .mac, during: during) { true } else { false }
        if !isCopy { SaidOnce.shared.did(text, by: .mac, during: during) }
        Session.shared.leave(aloud: !isCopy)
        isCalledWhileGone = false
    }

    /// "Wait", "hold on a second": said over a reply it did what it was for, and Claude would only start talking again.
    static func onlyAsksForQuiet(_ text: String) -> Bool { !words(text).isEmpty && words(text).allSatisfy(quietWords.contains) }
    private static let quietWords: Set<String> = ["wait", "hold", "on", "hey", "enough", "be", "quiet", "shut", "up", "a", "second", "sec", "minute", "moment", "just", "uh", "um", "oh"]

    /// Only "stop" and what people say around it, so "stop the music" is still a request.
    static func isStopCommand(_ text: String) -> Bool {
        if Chinese.isStop(text) { return true }
        let said = words(text)
        return said.contains("stop") && said.allSatisfy(stopWords.contains) || said.count == 1 && ["stopped", "stops", "stock"].contains(said[0])   // a lone "stop", misheard
    }
    private static let stopWords: Set<String> = ["stop", "it", "this", "that", "now", "please", "just", "ok", "okay", "no", "wait", "hey", "oh", "um", "uh", "aurafall", AppName.current.lowercased(),
                                                 "everything", "all", "right", "there", "here", "doing", "working", "talking", "what", "you're", "you", "are", "the", "task", "tasks"]

    static func requestAuthorization() async -> Bool {
        let speech = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        return speech && mic
    }
}

/// Receives mic buffers on the audio thread: keeps a 16 kHz copy for `Dictation` and feeds the live recognizer.
final class AudioTap: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var sink: PartialRecognizer?
    /// `deaf` and `overhearing`: Aurafall talks. `echoing`: it was just stopped by somebody, and its last words are still in the room.
    private enum Ear: Equatable { case open, deaf, overhearing, takingOver, echoing(until: Date) }
    private var ear = Ear.open
    private var loudness: Float = 0
    private var lastLoudAt = Date.distantPast, startedAt = Date.distantPast
    private var isWaiting = true   // nothing said yet, so old silence can go
    private var isAnnounced = false     // onVoice was called for what is being said now
    private var background: Float = 1   // how loud it is when nobody talks
    private static let waitingSamples = Int(Dictation.sampleRate) * 8
    private static let quietShare: Float = 0.15, loudnessFade: Float = 0.998
    /// A voice is this loud, even a mumble, and stands out this much. One that doesn't is still followed once there is live text.
    private static let voiceLevel: Float = 0.002, voiceOverBackground: Float = 4, backgroundRise: Float = 1.002
    /// Talking goes on while it is this much louder than what is always there, or with a loud fan it would never seem to end.
    private static let talkOverBackground: Float = 2

    /// The end of a sentence is often mumbled, so a voice that goes on this much softer still counts as talking, for a second.
    private var detector = SpeechDetector(), softLeft = 0, past: [(level: Float, isVoice: Bool)] = [], partSize = 1, taken = 0
    private static let softShare: Float = 0.03, softEnd = Int(Dictation.sampleRate)
    /// Not if others were already talking in the background, as then it is probably them. `step` is how many samples each part of the past has.
    private func isAmongOthers(_ step: Int) -> Bool {
        let half = Int(Dictation.sampleRate / 2) / step, began = past.firstIndex { $0.level > loudness / 2 } ?? 0
        return past[max(0, began - 5 * half)..<max(0, began - half)].filter(\.isVoice).count > half
    }

    /// Woken by name, it follows voices about as near as the one that said it, not a video or people across the room.
    private var nearLevel: Float = 0
    static let frame = Int(Dictation.sampleRate * 0.02)
    static let onset = Int(Dictation.sampleRate * 0.3), shortRequest = Int(Dictation.sampleRate * 2)
    var isOnlyNear: Bool { lock.withLock { nearLevel > 0 } }

    /// Measured from what was just said. Not from its loudest moment, which may be a key press.
    /// `share`: how much softer the rest may be.
    func followOnlyNear(_ share: Float) {
        // A single transcription may include earlier, louder conversation.
        // Use only the speaker after the last long pause to set proximity.
        let all = Self.levels(samplesSoFar())
        let levels = all.dropFirst(Self.latestOnset(all) / Self.frame), most = levels.max() ?? 0
        // A long, quieter conversation must not outvote the greeting.
        // Discard low frames and use a percentile to resist single clicks.
        let voiced = levels.filter { $0 > most * 0.3 }.sorted()
        lock.withLock { nearLevel = voiced.isEmpty ? 0 : voiced[voiced.count * 3 / 4] * share }
    }

    /// At least a quarter second without another close syllable, but with
    /// softer sound that could still be keeping the general speech gate open.
    static func hasDistantTail(_ samples: [Float]) -> Bool {
        let levels = levels(samples), tail = levels.suffix(13)
        guard levels.count >= 23, let peak = levels.max(), peak > voiceLevel,
              let end = tail.max(), end < peak * 0.2, end > voiceLevel else { return false }
        return levels.dropLast(13).count { $0 > peak * 0.3 } >= 6
    }

    /// Keep the consonants around the nearby phrase and taper the edges.
    /// Leave long requests and recordings without a distant tail untouched.
    static func closeRequest(_ samples: [Float]) -> [Float]? {
        guard samples.count < shortRequest, hasDistantTail(samples) else { return nil }
        let levels = levels(samples), peak = levels.max() ?? 0
        guard let first = levels.firstIndex(where: { $0 > peak * 0.24 }),
              let last = levels.lastIndex(where: { $0 > peak * 0.2 }),
              last - first < 60 else { return nil }
        let lower = max(0, (first - 6) * frame)
        let upper = min(samples.count, (last + 5) * frame)
        // Smooth expansion over 10 ms suppresses the distant speech
        // between syllables without a hard gate on quiet consonants.
        var result = [Float](repeating: 0, count: samples.count)
        let radius = frame / 4
        var energy = samples[lower..<(lower + radius)].reduce(0.0) { $0 + Double($1 * $1) }
        for i in lower..<upper {
            let left = max(lower, i - radius), right = min(upper, i + radius)
            let rms = Float(sqrt(max(0, energy) / Double(right - left)))
            let gain = min(1, max(0.01, rms / (peak * 0.5)))
            let fade = min(frame, i - lower, upper - i - 1)
            result[i] = samples[i] * gain * Float(fade) / Float(frame)
            if i - radius >= lower { energy -= Double(samples[left] * samples[left]) }
            if right < upper { energy += Double(samples[right] * samples[right]) }
        }
        return result
    }

    /// The nearest voice without the others before it and, if it was short, after it: they turn a "bye" into another word.
    /// `latest` is for the last thing said without a real pause, and `start` is where it begins.
    static func nearVoice(in samples: [Float], latest: Bool = false) -> (start: Int, samples: [Float]) {
        let levels = levels(samples), most = levels.max() ?? 0, second = Int(Dictation.sampleRate)
        let loud = levels.indices.filter { levels[$0] > most * 0.3 }
        guard let last = levels.lastIndex(where: { $0 > most * 0.2 }), var first = latest ? loud.last : loud.first else { return (0, samples) }
        if latest { for i in loud.reversed() { if (first - i) * frame > second * 2 / 5 { break }; first = i } }
        let start = max(0, first * frame - second / 10), end = min(samples.count, (last + 1) * frame + second / 20)
        guard end - start < second * 6 / 5 else { return (start, Array(samples[start...])) }   // a longer one makes sense anyway, and may end softly
        return (start, [Float](repeating: 0, count: second / 5) + samples[start..<end] + [Float](repeating: 0, count: second / 2))
    }

    /// The four-second window may still contain a louder sentence.
    /// Preserve the onset of the latest phrase and any short internal pauses.
    static func latestOnset(_ levels: [Float]) -> Int {
        var start = 0, previous: Int?
        for i in levels.indices where levels[i] > voiceLevel {
            if let previous, (i - previous - 1) * frame >= Int(longPause * Dictation.sampleRate) {
                start = max(0, i * frame - onset)
            }
            previous = i
        }
        return start
    }

    static func nameRetry(in samples: [Float]) -> (start: Int, samples: [Float])? {
        let start = latestOnset(levels(samples))
        guard let clear = clearName(in: Array(samples[start...])) else { return nil }
        return (start, clear)
    }

    /// For a possible fused farewell, split at the energy valley after
    /// the first vowel. Keep the consonant onset and bound the gain.
    static func nameAfterFarewell(in samples: [Float]) -> [Float]? {
        let levels = levels(samples)
        guard let start = levels.firstIndex(where: { $0 > voiceLevel }),
              let end = levels.lastIndex(where: { $0 > voiceLevel }),
              (20...70).contains(end - start) else { return nil }
        let search = (start + (end - start) / 5)...(start + (end - start) * 2 / 5)
        guard let split = search.min(by: { levels[$0] < levels[$1] }),
              let before = levels[start..<split].max(), let after = levels[split...end].max(),
              levels[split] < min(before, after) * 0.8 else { return nil }
        let suffix = samples[(split * frame)...]
        let gain = min(10, 0.8 / max(0.001, suffix.map { abs($0) }.max() ?? 0))
        return [Float](repeating: 0, count: Int(Dictation.sampleRate / 5)) + suffix.map { $0 * gain }
    }

    /// Only for a second read of a short name. Keep quiet edges, add clean
    /// padding and lift the level without amplifying silence or clipping peaks.
    static func clearName(in samples: [Float]) -> [Float]? {
        let second = Int(Dictation.sampleRate)
        guard samples.count <= 4 * second else { return nil }
        let levels = levels(samples), peak = levels.max() ?? 0
        guard peak > voiceLevel, peak < 0.06 else { return nil }
        let floor = max(voiceLevel, peak * 0.12)
        guard let first = levels.firstIndex(where: { $0 > floor }),
              let last = levels.lastIndex(where: { $0 > floor }),
              (last - first) * frame >= second / 5, (last - first) * frame < 2 * second else { return nil }
        let clip = samples[max(0, first * frame - second / 6)..<min(samples.count, (last + 1) * frame + second / 6)]
        let gain = min(12, 0.65 / clip.reduce(Float.zero) { max($0, abs($1)) })
        guard gain >= 1.5 else { return nil }
        return [Float](repeating: 0, count: second / 5) + clip.map { $0 * gain } + [Float](repeating: 0, count: second / 3)
    }

    static func levels(_ samples: [Float]) -> [Float] { stride(from: 0, to: samples.count - frame, by: frame).map { level(samples[$0..<$0 + frame]) } }
    static func level(_ samples: some Collection<Float>) -> Float { sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count))) }

    /// Called on the audio thread when someone starts talking.
    var onVoice: (@Sendable () -> Void)?
    /// Called on the audio thread when someone seems to talk while Aurafall does.
    var onTalkOver: (@Sendable () -> Void)?
    let talkOver = TalkOver()
    /// The room and the speakers go on for a moment after a reply was stopped.
    private static let echoTail: TimeInterval = 0.6

    /// Whether anybody can have been talking, even far away.
    var isAudible: Bool { Self.levels(samplesSoFar()).contains { $0 > Self.voiceLevel / 2 } }
    /// Seconds since the microphone last heard anything close to the speaker's own loudness.
    var quietTime: TimeInterval { Date().timeIntervalSince(lastLoud) }
    var lastLoud: Date { lock.withLock { lastLoudAt } }
    /// After this long somebody else may be the next to speak. `lastStart` is when anybody last did, noted here as whoever listens may be busy just then.
    static let longPause: TimeInterval = 0.8
    var lastStart: Date { lock.withLock { startedAt } }
    func keepEverything() { lock.withLock { isWaiting = false } }
    func waitForVoice() { lock.withLock { (isWaiting, isAnnounced) = (true, false); past = [] } }

    /// The microphone hears Aurafall's own sound, maybe louder than the user. Until it has gone, only what the detector takes for a voice counts as one.
    func expectChime() { lock.withLock { chimeEnds = Date() + TimeInterval(Chime.length) + Self.chimeDelay } }
    private var chimeEnds = Date.distantPast
    private static let chimeDelay: TimeInterval = 0.3   // macOS takes a moment to play it

    init() { DispatchQueue.global().async { SpeechDetector.prepare() } }   // or the first word would wait for it

    func setMuted(_ value: Bool, overhearing: Bool = false) {
        if value, overhearing { talkOver.begin() }
        lock.withLock {
            if value { ear = overhearing ? .overhearing : .deaf } else if ear == .deaf || ear == .overhearing { ear = .open }
        }
    }
    /// Goes on with what was said over the reply, as if it was being said now. The audio thread does it, so everything stays in order.
    func takeOver() { lock.withLock { ear = .takingOver } }

    /// `time` is when it began, by the clock that `AVAudioTime` uses.
    func ingest(_ buffer: AVAudioPCMBuffer, at time: TimeInterval? = nil) {
        let ear = lock.withLock { self.ear }
        if ear == .deaf { return }
        let resampled = Dictation.resample(buffer)
        guard ear != .open else { return take(resampled, buffer) }
        let (sound, isTalking) = talkOver.hear(resampled, at: time ?? AVAudioTime.seconds(forHostTime: mach_absolute_time()))
        switch ear {
        case .takingOver:
            passOn(talkOver.words(), as: buffer)
            change(from: ear, to: .echoing(until: Date() + Self.echoTail))
        case .echoing(let end):
            passOn(sound, as: buffer)
            guard Date() > end else { return }
            passOn(talkOver.rest(), as: buffer)
            change(from: ear, to: .open)
        default: if isTalking { onTalkOver?() }
        }
    }
    private func change(from old: Ear, to new: Ear) { lock.withLock { if ear == old { ear = new } } }   // unless the next reply has begun

    /// In parts as long as the microphone's, and in its format, as the live recognizer expects.
    private func passOn(_ sound: [Float], as buffer: AVAudioPCMBuffer) {
        let step = max(1, Int(Double(buffer.frameLength) / buffer.format.sampleRate * Dictation.sampleRate))
        for start in stride(from: 0, to: sound.count, by: step) {
            let part = Array(sound[start..<min(sound.count, start + step)])
            guard let whole = ChineseSpeech.buffer(part, rate: Dictation.sampleRate) else { continue }
            take(part, Dictation.convert(whole, to: buffer.format) ?? whole)
        }
    }

    private func take(_ resampled: [Float], _ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let mayBeChime = isWaiting && Date() < chimeEnds
        if mayBeChime { detector.hear(resampled) }
        let level = mayBeChime && !detector.hearsVoice ? 0 : Self.level(resampled)
        samples += resampled
        taken += resampled.count
        if isWaiting, samples.count > 2 * Self.waitingSamples { samples = Array(samples.suffix(Self.waitingSamples)) }
        // A louder utterance must not set the threshold for the next one.
        // Keep the continuous noise estimate and the separate near-voice gate.
        if (sink == nil || isWaiting && !isAnnounced) && Date().timeIntervalSince(lastLoudAt) >= Self.longPause {
            loudness = 0
        }
        loudness = max(level, loudness * Self.loudnessFade)
        let isLoud = level > max(loudness * Self.quietShare, nearLevel, background * Self.talkOverBackground)
        if !isWaiting { past.append((level, detector.hear(resampled))) }
        partSize = max(1, resampled.count)
        softLeft = isLoud ? Self.softEnd : softLeft - resampled.count
        if isLoud || detector.hearsVoice && softLeft > 0 && level > max(loudness * Self.softShare, nearLevel * 0.7) && !isAmongOthers(resampled.count) {
            let now = Date()
            if now.timeIntervalSince(lastLoudAt) >= Self.longPause { startedAt = now }
            lastLoudAt = now
        }
        if level > 0 { background = min(level, background * Self.backgroundRise) }
        let candidate = isLoud && isWaiting && !isAnnounced && level > max(Self.voiceLevel, background * Self.voiceOverBackground)
        // A single loud frame from a distant voice can cross the threshold.
        // Keep the onset in the rolling buffer while confirming 40 ms of speech.
        let isVoice = candidate && (nearLevel == 0 || resampled.count >= 2 * Self.frame ||
            Self.levels(Array(samples.suffix(6 * Self.frame))).count { $0 > nearLevel } >= 2)
        if isVoice {
            isAnnounced = true
            let before = samples.suffix(3 * Int(Dictation.sampleRate))
            detector = SpeechDetector()
            past = stride(from: before.startIndex, through: before.endIndex - resampled.count, by: resampled.count).map { (Self.level(before[$0..<$0 + resampled.count]), detector.hear(before[$0..<$0 + resampled.count])) }
            if nearLevel > 0 { samples = Array(samples.suffix(Self.onset)) }   // without what others said before
        }
        let sink = self.sink
        lock.unlock()
        sink?.append(buffer)
        if isVoice { onVoice?() }
    }

    /// Whether anybody speaks in the samples so far, or that can't be told.
    var hasHeardVoice: Bool { !SpeechDetector.works || lock.withLock { past.suffix(samples.count / partSize + 1).contains(where: \.isVoice) } }
    func keepLast(_ seconds: TimeInterval) { lock.withLock { samples = Array(samples.suffix(Int(seconds * Dictation.sampleRate))) } }
    func drop(_ count: Int) { lock.withLock { samples = Array(samples.dropFirst(count)) } }
    func samplesSoFar() -> [Float] { lock.withLock { samples } }
    /// The same, and where in all that was ever heard they begin.
    func window() -> (start: Int, samples: [Float]) { lock.withLock { (taken - samples.count, samples) } }

    /// Recognition runs concurrently with capture. Only retire the sentence
    /// we actually checked, keeping the onset of a possible quiet next word.
    func finishName(ifUnchanged end: Date) -> Bool {
        lock.withLock {
            guard lastLoudAt == end else { return false }
            samples = Array(samples.suffix(Self.onset))
            past = []
            (isWaiting, isAnnounced, loudness, softLeft) = (true, false, 0, 0)
            return true
        }
    }

    func takeSamples() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let taken = samples
        samples = []
        past = []
        (isWaiting, isAnnounced, loudness, softLeft) = (true, false, 0, 0)
        return taken
    }

    /// `catchesUp`: the recognizer also gets what was said before it was there.
    func reset(sink: PartialRecognizer?, keepSamples: Bool = false, catchesUp: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        // Before anything newer. The old recognizer wants everything in the microphone's own format, so it does without.
        if catchesUp, sink is AnalyzerPartials, let before = ChineseSpeech.buffer(samples, rate: Dictation.sampleRate) { sink?.append(before) }
        self.sink = sink
        if !keepSamples { (samples, past, isWaiting, isAnnounced, nearLevel, loudness, softLeft) = ([], [], true, false, 0, 0, 0) }
    }
}

protocol PartialRecognizer: AnyObject, Sendable {
    func append(_ buffer: AVAudioPCMBuffer)
    /// Ends the audio and returns the recognizer's final text.
    func finish() async -> String?
    func cancel()
}

/// macOS 26 SpeechAnalyzer + SpeechTranscriber. Never downloads the model: if it isn't installed we fall back.
final class AnalyzerPartials: PartialRecognizer, @unchecked Sendable {
    private let analyzer: SpeechAnalyzer
    private let format: AVAudioFormat
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let results: Task<String, Never>
    private static let locale = Locale(identifier: "en-US")
    /// macOS wants an app to claim a language before using it, and will refuse otherwise in a later version. Once is enough.
    private static let claimed = Task {
        do { try await AssetInventory.reserve(locale: locale) } catch { NSLog("Aurafall voice: couldn't reserve en-US: \(error)") }
    }

    private init(analyzer: SpeechAnalyzer, format: AVAudioFormat, input: AsyncStream<AnalyzerInput>.Continuation, results: Task<String, Never>) {
        self.analyzer = analyzer; self.format = format; self.input = input; self.results = results
    }

    /// `wordByWord`: each word a quarter of a second after it was said, not several once a second, but without punctuation.
    static func make(wordByWord: Bool = false, hints: [String] = [], onText: @escaping @Sendable (String) -> Void) async -> AnalyzerPartials? {
        await claimed.value
        if wordByWord, await DictationTranscriber.installedLocales.contains(where: { $0.identifier(.bcp47) == "en-US" }) {
            let dictation = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [], reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [])
            if let ready = await start(dictation, text: { $0.text }, onText: onText) { return ready }
        }
        // Without fastResults the last words show up about 3 s after they were said.
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        let status = await AssetInventory.status(forModules: [transcriber])
        // status() can report .supported even when installedLocales already has the model, so accept either.
        let installed = await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == "en-US" }
        guard status == .installed || installed else {
            NSLog("Aurafall voice: SpeechTranscriber en-US model is \(status), not installed; using SFSpeechRecognizer for live text")
            return nil
        }
        return await start(transcriber, hints: hints, text: { $0.text }, onText: onText)
    }

    private static func start<Module: SpeechModule>(_ module: Module, hints: [String] = [], text textOf: @escaping @Sendable (Module.Result) -> AttributedString, onText: @escaping @Sendable (String) -> Void) async -> AnalyzerPartials? {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { return nil }
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let analyzer = SpeechAnalyzer(modules: [module])
        if !hints.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = hints
            try? await analyzer.setContext(context)
        }
        do { try await analyzer.start(inputSequence: stream) } catch {
            NSLog("Aurafall voice: SpeechAnalyzer failed to start: \(error)")
            return nil
        }
        let results = Task {
            var final = "", volatile = ""
            do {
                for try await result in module.results {
                    let text = String(textOf(result).characters)
                    if result.isFinal { final += text; volatile = "" } else { volatile = text }
                    onText((final + volatile).trimmingCharacters(in: .whitespaces))
                }
            } catch {}
            return final.trimmingCharacters(in: .whitespaces)
        }
        return AnalyzerPartials(analyzer: analyzer, format: format, input: input, results: results)
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let converted = Dictation.convert(buffer, to: format) else { return }
        input.yield(AnalyzerInput(buffer: converted))
    }

    func finish() async -> String? {
        input.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        return await results.value
    }

    func cancel() {
        input.finish()
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }
}

/// Older SFSpeechRecognizer, used only when the SpeechTranscriber model isn't installed.
final class SFPartials: PartialRecognizer, @unchecked Sendable {
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var latest: String?
    private let completion = AsyncStream<Void>.makeStream()

    init?(hints: [String] = [], onText: @escaping @Sendable (String) -> Void) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), recognizer.isAvailable else { return nil }
        request.contextualStrings = hints
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition   // audio stays on the Mac
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let text = result?.bestTranscription.formattedString {
                self.lock.withLock { self.latest = text }
                onText(text)
            }
            if result?.isFinal == true || error != nil { self.completion.continuation.finish() }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }

    func finish() async -> String? {
        request.endAudio()
        // A recognizer may never deliver a final callback. End the stream even in that case.
        let timeout = Task { [completion] in
            try await Task.sleep(for: .milliseconds(300))
            completion.continuation.finish()
        }
        for await _ in completion.stream {}
        timeout.cancel()
        task?.cancel()
        return lock.withLock { latest }
    }

    func cancel() {
        completion.continuation.finish()
        task?.cancel()
    }
}
