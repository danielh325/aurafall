import AVFoundation
import Speech

/// Streaming dictation: live partials from Apple's SpeechAnalyzer go into the bar; as soon as the
/// microphone goes quiet the whole utterance is transcribed again by `Dictation` and Claude gets a head start.
/// Speaking while the agent works sends a follow-up so the user can redirect it.
@MainActor
final class Voice {
    static let shared = Voice()

    /// How long a pause ends the request: short for a complete instant command, long when the sentence is clearly unfinished.
    static func pause(after text: String, instant: Bool) -> TimeInterval {
        if instant { return 0.35 }
        return unfinishedEndings.contains(words(text).last ?? "") || isOnlyAddressed(text) ? unfinishedPause : 0.7
    }
    /// "Ask ChatGPT…", "Tell Claude Code…", "commit it with the message…": what to say to them is still to come. A last "to" is often heard as "2".
    private static func isOnlyAddressed(_ text: String) -> Bool {
        QuickRoute.core(text).range(of: #"(?:^|\b(?:and|then)\s+)(?:ask|tell|message|text|email|have)\s+(?:claude\s+code|\w+|\w+(?:\s+\w+)?\s+(?:too|two|2))$|\bwith\s+the\s+message$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    private static let unfinishedPause: TimeInterval = 1.8
    /// How often to look at whose voice it is while someone keeps talking.
    private static let earEvery: TimeInterval = 0.6
    /// How long it has to be quiet for each look at the words. The first gives Claude a head start, but can miss a soft last letter
    /// ("tests" → "test"); the second is what counts.
    private static let looks: [TimeInterval] = [0.1, 0.25]
    /// Where it is never quiet, live text that has stopped changing for this long ends the request.
    private static let noisyPause: TimeInterval = 2.5
    /// Real speech has live text by now; without any it was only a noise.
    private static let noWordsLimit: TimeInterval = 2

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }
    private static let unfinishedEndings: Set<String> = ["um", "uh", "er", "hmm", "and", "or", "but", "then", "so", "because", "the", "a", "an", "my", "to", "for", "of", "from", "with", "into", "about", "if", "whether", "called", "named", "saying"]

    private var engine: AVAudioEngine?
    private var deviceChange: NSObjectProtocol?
    let tap = AudioTap()
    private var partials: PartialRecognizer?
    private var utterance = 0   // bumped per utterance so a finished recognizer's late results are ignored
    private var follower: Task<Void, Never>?   // waits for the end of the current request
    private var liveText = "", liveTextChanged = Date()
    private var openedAhead: String?   // the app already opened for the current request

    private var standby: Task<Void, Never>?   // keeps the microphone on for "Hi Jarvis"
    private var isForName = false             // the microphone was opened to wait for its name
    private var farWords = 0                  // how much of the live text was said by others in the room
    private var ear = OwnWords()              // whose the current request is

    func toggle() {
        if Session.shared.micOn { stop() } else { Task { await start() } }
    }

    func start() async {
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
        } catch {
            session.reply = "Couldn't start the microphone: \((error as? ToolError)?.message ?? error.localizedDescription)"
        }
    }

    func openMicrophone(forName: Bool = false) throws {
        closeMicrophone()
        isForName = forName
        let engine = AVAudioEngine()   // a used one keeps the last device's format, which crashes with another device
        let input = engine.inputNode
        if forName, let own = Microphone.builtInInsteadOfBluetooth() { try input.auAudioUnit.setDeviceID(own) }
        guard input.outputFormat(forBus: 0).sampleRate > 0 else { throw ToolError.failed("no microphone is connected") }
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [tap] buffer, _ in
            tap.ingest(buffer)
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
        // macOS stops the microphone whenever a sound device changes, such as AirPods connecting.
        deviceChange = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
            Task { @MainActor in await Voice.shared.reopenMicrophone() }
        }
    }

    private func closeMicrophone() {
        if let deviceChange { NotificationCenter.default.removeObserver(deviceChange) }
        engine?.stop()
        (engine, deviceChange) = (nil, nil)
    }

    private func reopenMicrophone() async {
        try? await Task.sleep(for: Speaker.deviceSettles)
        guard let engine, !engine.isRunning else { return }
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

    /// Ignores the microphone while Aurafall talks, so it never answers itself.
    func setMuted(_ muted: Bool) { tap.setMuted(muted) }

    func stop() {
        follower?.cancel()
        follower = nil
        Agent.shared.cancelEarly()
        closeMicrophone()
        utterance += 1
        partials?.cancel()
        partials = nil
        openedAhead = nil
        liveText = ""
        tap.reset(sink: nil)
        Session.shared.micOn = false
        openForName()
    }

    // MARK: "Hi Jarvis"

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
                if engine?.isRunning != true { openForName() }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func openForName() {
        guard standby != nil, !Session.shared.micOn else { return }
        waitForName()
        do { try openMicrophone(forName: true) } catch { NSLog("Aurafall voice: can't wait for its name: \(error)") }
    }

    /// Everything but the microphone itself.
    func waitForName() { tap.onVoice = { Task { @MainActor in Voice.shared.follow() } } }

    /// Follows what is being said until there is a pause. It is only ever turned into text on this Mac, and forgotten unless the name is in it.
    /// With "Only my voice" on, what others say isn't even turned into text.
    private func listenForName() async {
        var lookedAt: Date?, nextLook = Date().addingTimeInterval(Self.nameLookEvery)   // when the voice looked at last had ended
        while tap.quietTime < Self.nameGivenUp || lookedAt != tap.lastLoud {
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled else { return }
            let voiceEnd = tap.lastLoud
            let isPause = tap.quietTime >= Self.looks[1]
            guard isPause ? lookedAt != voiceEnd : Date() > nextLook else { continue }
            (lookedAt, nextLook) = (voiceEnd, Date().addingTimeInterval(Self.nameLookEvery))
            tap.keepLast(Self.nameWindow)
            let heard = tap.samplesSoFar(), near = AudioTap.nearVoice(in: heard, latest: true), mayWake = !Self.isScreenLocked() && !Away.isUserGone()
            let who = mayWake ? await VoiceCheck.shared.verdict(near.samples) : .someoneElse
            guard !Task.isCancelled else { return }
            if who == .someoneElse {
                tap.keepLast(Self.nameOnset)   // the owner may be the next to speak
                continue
            }
            // When others are talking too, the name is easily lost among their words, so then also on its own.
            for (start, samples) in isPause && near.start > AudioTap.onset ? [(0, heard), near] : [(0, heard)] {
                let text = await Dictation.shared.transcribe(samples)
                guard !Task.isCancelled else { return }
                guard let text, let rest = Self.name.rest(of: text) else { continue }
                guard who.isObeyed else {
                    tap.drop(heard.count)
                    VoiceCheck.shared.turnedAway(who)
                    break
                }
                tap.drop(start)
                return await wake(saying: rest)
            }
        }
        follower = nil
        _ = tap.takeSamples()
    }
    /// While someone keeps talking: how often to look for the name, and how far back.
    private static let nameLookEvery: TimeInterval = 1.5, nameWindow: TimeInterval = 4, nameOnset: TimeInterval = 0.5
    private static let nameGivenUp: TimeInterval = 0.8

    /// Nobody should be able to use a locked Mac by talking to it.
    static var isScreenLocked = { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true }   // tests also run while the Mac is locked

    /// Shows the bar and listens. `rest` is what was already said after the name; the recording goes on, so nothing is lost.
    private func wake(saying rest: String) async {
        let session = Session.shared
        let isDone = rest.isEmpty && tap.quietTime >= Self.looks[1], nameEnded = tap.lastLoud
        tap.followOnlyNear(VoiceCheck.shared.isOn ? 0.1 : 0.2)   // where others are known by their voice, the owner may mumble the rest
        if isDone { _ = tap.takeSamples() }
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
        tap.reset(sink: recognizer, keepSamples: true)
        session.micOn = true
        if !isDone || tap.lastLoud != nameEnded { follow() }   // still talking, or again already
    }

    /// Said again while it is already listening, its name isn't part of the request.
    private func withoutName(_ text: String) -> String {
        AppSettings.shared.wakeByName ? Self.name.rest(of: text) ?? text : text
    }
    static func isGoodbye(_ text: String) -> Bool { name.isGoodbye(text) }

    /// Apple's new on-device SpeechTranscriber when its model is installed, else the older SFSpeechRecognizer.
    private func makePartials() async -> PartialRecognizer? {
        utterance += 1
        farWords = 0
        ear = OwnWords()
        let id = utterance
        let onText: @Sendable (String) -> Void = { text in Task { @MainActor in Voice.shared.heard(text, utterance: id) } }
        if let analyzer = await AnalyzerPartials.make(onText: onText) { return analyzer }
        return SFPartials(onText: onText)
    }

    /// Until then nothing is shown, and nothing is done ahead.
    private var isOwner: Bool { !VoiceCheck.shared.isOn || ear.isOwner }

    private func heard(_ words: String, utterance id: Int) {
        guard id == utterance, Session.shared.micOn else { return }
        let count = words.split(separator: " ").count
        if tap.isOnlyNear, follower == nil { farWords = count; return }
        let near = farWords == 0 ? words : words.split(separator: " ").dropFirst(farWords).joined(separator: " ")
        let text = withoutName(HeardNames.correct(near))
        guard !text.isEmpty || words.isEmpty else { return }   // only its name
        let session = Session.shared
        if isOwner { session.input = text }
        if Self.isStopCommand(text), session.isWorking {
            session.input = ""
            session.stop()
            return
        }
        guard AppSettings.shared.voiceAutoSend, !text.isEmpty else { return }
        if Self.words(text) != Self.words(liveText) { liveTextChanged = Date() }
        liveText = text
        openAhead(text)
        follow()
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
        ear = OwnWords()
        var transcript: String?, isInstant = false, looked = 0, hasBegun = false, who = VoiceCheck.Verdict.off, nextEar = began + Self.earEvery
        func startOver() {
            (transcript, isInstant, looked, hasBegun, who) = (nil, false, 0, false, .off)
            Agent.shared.cancelEarly()
        }
        while true {
            try? await Task.sleep(for: .milliseconds(15))
            guard !Task.isCancelled else { return }
            if tap.quietTime < Self.looks[0] {
                if looked > 0 { startOver() }
                if liveText.isEmpty { if Date().timeIntervalSince(began) > Self.noWordsLimit { return ignoreNoise() } }
                else if Date().timeIntervalSince(liveTextChanged) > Self.noisyPause { return await endRequest(nil) }
                if VoiceCheck.shared.isOn, Date() > nextEar {
                    let wasOwner = isOwner, isOver = await ear.pick(from: tap.samplesSoFar()).isOver
                    guard !Task.isCancelled else { return }
                    if isOver { return await endRequest(nil) }   // no need to wait until the others are quiet too
                    if isOwner, !wasOwner, !liveText.isEmpty {
                        session.input = liveText
                        openAhead(liveText)
                    }
                    if !isOwner, wasOwner { session.input = "" }
                    nextEar = Date() + Self.earEvery
                }
                continue
            }
            if looked < Self.looks.count, tap.quietTime >= Self.looks[looked] {
                let voiceEnd = tap.lastLoud
                if !liveText.isEmpty, isOwner { Agent.shared.glanceAhead() }
                let said = tap.samplesSoFar(), heard = await ear.words(in: said)
                var text = heard.text.map { withoutName($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                // Others in the room can turn "bye" or "scroll down" into something else, so a short one is also looked at on its own.
                if tap.isOnlyNear, said.count < AudioTap.shortRequest, let all = text, !session.isInstant(all),
                   let alone = await Dictation.shared.transcribe(AudioTap.nearVoice(in: said).samples), session.isInstant(alone) || Self.name.rest(of: alone) == "" { text = withoutName(alone) }
                who = heard.who
                guard !Task.isCancelled else { return }
                guard tap.lastLoud == voiceEnd else {   // they went on talking
                    startOver()
                    continue
                }
                looked += 1
                if let text, !Self.sameWords(text, transcript) {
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
            if let transcript, who.isObeyed, !hasBegun, !liveText.isEmpty, Self.pause(after: transcript, instant: false) < Self.unfinishedPause {
                hasBegun = true
                session.startEarly(transcript, alsoHeard: ear.isCut ? nil : Self.other(liveText, than: transcript))
            }
            guard looked == Self.looks.count else { continue }
            // Of a mumbled short command, Apple's recognizer may get what the model didn't. With fewer words it may only be the beginning.
            if let said = transcript, !isInstant, who.isObeyed, !ear.isCut, Self.words(liveText).count >= Self.words(said).count, session.isInstant(liveText) { (transcript, isInstant) = (liveText, true) }
            if let transcript, who.isObeyed, Self.isGoodbye(transcript) {
                session.input = ""
                return session.leave()
            }
            if transcript == "" {   // only its name
                _ = tap.takeSamples()
                return ignoreNoise()
            }
            if isInstant || !liveText.isEmpty {
                if tap.quietTime >= Self.pause(after: transcript ?? liveText, instant: isInstant) { return await endRequest(transcript, by: who) }
            } else if tap.quietTime > Self.noWordsLimit { return ignoreNoise() }
        }
    }

    private func ignoreNoise() {
        follower = nil
        openedAhead = nil
        Agent.shared.cancelEarly()
        tap.waitForVoice()
    }

    /// Brings the first app of a request to the front while the user is still saying the rest.
    /// `atPause`: the last word is complete, so "open Notes" will do; else something has to follow the name.
    private func openAhead(_ text: String, atPause: Bool = false) {
        guard isOwner, Session.shared.isFree, !ReactionLog.shared.knowsBetter(text), let app = QuickRoute.firstApp(in: text, soFar: atPause, appNamed: AppControl.installedName), app != openedAhead else { return }
        openedAhead = app
        Agent.shared.startOpening(app)
    }

    /// Apple's live text, if it says something else: each hears some of what the other misses. Half a sentence is only late.
    static func other(_ live: String, than transcript: String) -> String? {
        sameWords(live, transcript) || words(live).count * 2 < words(transcript).count || live.isEmpty ? nil : live
    }

    /// Whether two transcripts differ only in spacing, case or punctuation.
    static func sameWords(_ a: String, _ b: String?) -> Bool { b.map { words(a).joined() == words($0).joined() } ?? false }

    /// Sends the finished request and starts listening afresh. Without a transcript, Apple's final text is used.
    /// From someone else only "stop" counts: it is harmless and may be urgent.
    private func endRequest(_ transcript: String?, by who: VoiceCheck.Verdict = .off) async {
        utterance += 1   // late results for this request must not count towards the next
        openedAhead = nil
        let session = Session.shared, finished = partials, samples = tap.takeSamples(), live = liveText, ear = ear
        follower = nil
        liveText = ""
        let listening = Task {
            let fresh = await makePartials()
            guard session.micOn else { fresh?.cancel(); return }   // the request was "stop" or "bye"
            partials = fresh
            tap.reset(sink: partials, keepSamples: true)
        }
        var text = transcript, who = who
        if text != nil { finished?.cancel() } else {
            (text, who) = await ear.words(in: samples)
            if text == nil { text = await finished?.finish().map(HeardNames.correct) } else { finished?.cancel() }
        }
        let heard = withoutName(text ?? live).trimmingCharacters(in: .whitespacesAndNewlines)
        guard session.micOn else { return }
        if ear.isOwner || !VoiceCheck.shared.isOn { session.input = "" }   // what others say never got there
        let isIgnored = !who.isObeyed && !session.asksToStop(heard)
        if isIgnored, !heard.isEmpty { VoiceCheck.shared.turnedAway(who) }
        if heard.isEmpty || isIgnored { Agent.shared.cancelEarly() } else { session.submit(heard, alsoHeard: ear.isCut ? nil : Self.other(live, than: heard)) }
        await listening.value
    }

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
    private var muted = false
    private var loudness: Float = 0
    private var lastLoudAt = Date.distantPast
    private var isWaiting = true   // nothing said yet, so old silence can go
    private var isAnnounced = false     // onVoice was called for what is being said now
    private var background: Float = 1   // how loud it is when nobody talks
    private static let waitingSamples = Int(Dictation.sampleRate) * 8
    private static let quietShare: Float = 0.15, loudnessFade: Float = 0.998
    /// A voice is this loud, even a mumble, and stands out this much. One that doesn't is still followed once there is live text.
    private static let voiceLevel: Float = 0.002, voiceOverBackground: Float = 4, backgroundRise: Float = 1.002

    /// The end of a sentence is often mumbled, so a voice that goes on this much softer still counts as talking, for a second.
    private var detector = SpeechDetector(), softLeft = 0, past: [(level: Float, isVoice: Bool)] = []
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
        let levels = Self.levels(samplesSoFar()), most = levels.max() ?? 0
        let voiced = levels.filter { $0 > most * Self.quietShare }.sorted()
        lock.withLock { nearLevel = voiced.isEmpty ? 0 : voiced[voiced.count * 3 / 4] * share }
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
    static func levels(_ samples: [Float]) -> [Float] { stride(from: 0, to: samples.count - frame, by: frame).map { level(samples[$0..<$0 + frame]) } }
    private static func level(_ samples: some Collection<Float>) -> Float { sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count))) }

    /// Called on the audio thread when someone starts talking.
    var onVoice: (@Sendable () -> Void)?

    /// Seconds since the microphone last heard anything close to the speaker's own loudness.
    var quietTime: TimeInterval { Date().timeIntervalSince(lastLoud) }
    var lastLoud: Date { lock.withLock { lastLoudAt } }
    func keepEverything() { lock.withLock { isWaiting = false } }
    func waitForVoice() { lock.withLock { (isWaiting, isAnnounced) = (true, false) } }

    init() { DispatchQueue.global().async { SpeechDetector.prepare() } }   // or the first word would wait for it

    func setMuted(_ value: Bool) { lock.lock(); muted = value; lock.unlock() }

    func ingest(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); let skip = muted; lock.unlock()
        if skip { return }
        let resampled = Dictation.resample(buffer)
        let level = Self.level(resampled)
        lock.lock()
        samples += resampled
        if isWaiting, samples.count > 2 * Self.waitingSamples { samples = Array(samples.suffix(Self.waitingSamples)) }
        loudness = max(level, loudness * Self.loudnessFade)
        let isLoud = level > max(loudness * Self.quietShare, nearLevel)
        if !isWaiting { past.append((level, detector.hear(resampled))) }
        softLeft = isLoud ? Self.softEnd : softLeft - resampled.count
        if isLoud || detector.hearsVoice && softLeft > 0 && level > loudness * Self.softShare && !isAmongOthers(resampled.count) { lastLoudAt = Date() }
        if level > 0 { background = min(level, background * Self.backgroundRise) }
        let isVoice = isLoud && isWaiting && !isAnnounced && level > max(Self.voiceLevel, background * Self.voiceOverBackground)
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

    func keepLast(_ seconds: TimeInterval) { lock.withLock { samples = Array(samples.suffix(Int(seconds * Dictation.sampleRate))) } }
    func drop(_ count: Int) { lock.withLock { samples = Array(samples.dropFirst(count)) } }
    func samplesSoFar() -> [Float] { lock.withLock { samples } }

    func takeSamples() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let taken = samples
        samples = []
        (isWaiting, isAnnounced) = (true, false)
        return taken
    }

    func reset(sink: PartialRecognizer?, keepSamples: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        self.sink = sink
        if !keepSamples { (samples, isWaiting, isAnnounced, nearLevel) = ([], true, false, 0) }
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

    static func make(onText: @escaping @Sendable (String) -> Void) async -> AnalyzerPartials? {
        await claimed.value
        // Without fastResults the last words show up about 3 s after they were said.
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        let status = await AssetInventory.status(forModules: [transcriber])
        // status() can report .supported even when installedLocales already has the model, so accept either.
        let installed = await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == "en-US" }
        guard status == .installed || installed else {
            NSLog("Aurafall voice: SpeechTranscriber en-US model is \(status), not installed; using SFSpeechRecognizer for live text")
            return nil
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return nil }
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        do { try await analyzer.start(inputSequence: stream) } catch {
            NSLog("Aurafall voice: SpeechAnalyzer failed to start: \(error)")
            return nil
        }
        let results = Task {
            var final = "", volatile = ""
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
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

    init?(onText: @escaping @Sendable (String) -> Void) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), recognizer.isAvailable else { return nil }
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition   // audio stays on the Mac
        task = recognizer.recognitionTask(with: request) { [weak self] result, _ in
            guard let text = result?.bestTranscription.formattedString else { return }
            self?.lock.withLock { self?.latest = text }
            onText(text)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }

    func finish() async -> String? {
        request.endAudio()
        task?.cancel()
        return lock.withLock { latest }
    }

    func cancel() { task?.cancel() }
}
