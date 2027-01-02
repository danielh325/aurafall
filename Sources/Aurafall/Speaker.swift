import AVFoundation

/// Reads replies aloud with Kokoro, or one of the Mac's own voices. Nothing leaves the computer.
@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    private static let echoTail: Duration = .milliseconds(250)   // the room keeps sounding briefly after speech ends
    nonisolated static let deviceSettles: Duration = .milliseconds(300)   // a new sound device isn't usable at once

    private let synthesizer = AVSpeechSynthesizer()
    private var playback: Task<Void, Never>?
    private var script: Script?
    static var volume: Float = 1   // tests are silent
    /// In quiet hours what the user asked for is said quietly.
    private var volume: Float { Self.volume * (QuietHours.isNow() ? QuietHours.volume : 1) }
    private var onSaid: ((ObjectIdentifier) -> Void)?
    var isSpeaking: Bool { playback != nil }

    override private init() {
        super.init()
        synthesizer.delegate = self
    }

    /// `here` is for the Mac itself, even if a phone asked last.
    func say(_ text: String?, here: Bool = false, language: Language? = nil) {
        if !here, PhoneLink.shared.origin != nil { return PhoneLink.shared.say(text) }
        guard maySpeak, let text = text?.plainText, !text.isWordless else { return }
        let script = Script(text)
        if !here { script.onSound = TimingLog.shared.reading() }
        read(script, in: language ?? Language.of(text))
    }

    /// For what the user has asked for. In quiet hours a task they scheduled earlier says nothing.
    private var maySpeak: Bool {
        AppSettings.shared.speakReplies && !(QuietHours.isNow() && TaskScheduler.shared.isUnasked) && isSomeoneHere && !(Session.shared.micOn && !Session.shared.input.isEmpty)   // never talk over the user
    }

    private var isSomeoneHere: Bool { !Away.isUserGone() || Voice.shared.isCalledWhileGone }

    var answersToItsName: Bool { AppSettings.shared.greetsBack && AppSettings.shared.speakReplies && !QuietHours.isNow() && isSomeoneHere }

    /// Answers to its name, so that whoever said it knows it is listening.
    func greet() {
        guard maySpeak, !QuietHours.isNow(), !isSpeaking else { return }
        let hi = Script(Voice.greeting)
        hi.isBrief = true   // the microphone has to be free again at once
        self.hi = hi
        read(hi, in: .en)
    }

    /// Answers "bye". The microphone hears nothing meanwhile, so it doesn't answer itself.
    func sayGoodbye() {
        guard answersToItsName, !isSpeaking else { return }
        let bye = Script(Voice.farewell)
        bye.isBrief = true
        read(bye, in: .en)
        farewell = bye
    }
    private var farewell: Script?, hi: Script?
    /// A phone answers to the name instead.
    func takeBackHi() { if let hi { stop(hi) } }
    var isSayingGoodbye: Bool { isSpeaking && farewell != nil && script === farewell }

    /// Says something short while the user waits for the reply, which then follows it. False if this isn't the moment.
    func fillIn(_ text: String, in language: Language) -> Bool {
        if PhoneLink.shared.origin != nil { return PhoneLink.shared.fillIn(text) }
        guard maySpeak, !QuietHours.isNow(), !isSpeaking else { return false }
        let words = Script(text)
        read(words, in: language)
        filler = words
        return true
    }
    private var filler: Script?
    var isFillingIn: Bool { isSpeaking && filler != nil && script === filler }

    /// Starts on a reply that is still being written. Add the rest to what this returns, then `finish` it. Nil if nobody is to hear it now.
    func begin(_ text: String) -> Script? {
        if PhoneLink.shared.origin != nil { return PhoneLink.shared.begin(text.plainText) }
        let text = text.plainText
        guard maySpeak, !text.isEmpty else { return nil }
        let script = Script()
        script.onSound = TimingLog.shared.reading()
        script.add(text)
        read(script, in: Language.of(text))
        script.onMore = { [weak self, weak script] in if let script, self?.script === script { Voice.shared.replyGoesOn(script.text) } }
        return script
    }

    func isReading(_ script: Script) -> Bool { self.script === script || next?.script === script }
    /// Ends this one, and leaves what is said before it alone.
    func stop(_ script: Script) {
        if self.script === script { return stop() }
        guard next?.script === script else { return }
        waiting?.cancel()
        (next, waiting) = (nil, nil)
    }
    private var next: (script: Script, language: Language)?, waiting: Task<Void, Never>?   // until "bye" or a filler has been said

    func finish(_ script: Script, with rest: String, whole: String) {
        script.add(rest.plainText)
        script.end()
        PhoneLink.shared.replyIsWhole(whole.plainText, script)
    }

    private func read(_ script: Script, in language: Language) {
        if isSayingGoodbye || isFillingIn {   // "open Notes, bye Jarvis": what came of it is told after the "bye", not over it
            next?.script.end()
            next = (script, language)
            guard waiting == nil else { return }
            waiting = Task {
                while isSayingGoodbye || isFillingIn { try? await Task.sleep(for: .milliseconds(20)); if Task.isCancelled { return } }
                let after = next
                (next, waiting) = (nil, nil)
                if let after { read(after.script, in: after.language) }
            }
            return
        }
        stop()
        self.script = script
        let settings = AppSettings.shared, natural = language.isChinese ? NaturalVoice.mandarin : .shared
        guard let voice = language.isChinese ? NaturalVoice.mandarinID(chosen: settings.mandarinVoiceID) : NaturalVoice.id(chosen: settings.voiceID), natural.isReady() else { return readWithMacVoice(script, in: language) }
        Voice.shared.setMuted(true, saying: script.text)
        playback = Task {
            do {
                try await natural.play(script, voice: voice, volume: volume)
                try await Task.sleep(for: Self.echoTail)
                await Voice.shared.heardOut()
            } catch {
                guard !Task.isCancelled else { return }
                NSLog("Aurafall voice: Kokoro failed, using the Mac's voice: \(error)")
                return readWithMacVoice(script, in: language)
            }
            guard !Task.isCancelled else { return }   // stopped, or a newer reply is playing
            playback = nil
            Voice.shared.setMuted(false)
        }
    }

    private func readWithMacVoice(_ script: Script, in language: Language) {
        Voice.shared.setMuted(true)   // shortcut: its sound isn't known here, so it can't be talked over. Play it through `NaturalVoice` if people use these voices.
        let voice = (language.isChinese ? ChineseVoice.macVoice : nil) ?? Self.voice(chosen: AppSettings.shared.voiceID)   // an English voice can't read Chinese
        let (said, tell) = AsyncStream<ObjectIdentifier>.makeStream()
        onSaid = { tell.yield($0) }
        playback = Task {
            var left: [AVSpeechUtterance] = [], count = 0
            while let text = await script.part(count) {
                guard !Task.isCancelled else { return }
                let utterance = AVSpeechUtterance(string: text)
                utterance.voice = voice
                utterance.volume = self.volume
                utterance.rate = script.isBrief ? AVSpeechUtteranceDefaultSpeechRate : Tempo.rate(AppSettings.shared.speechSpeed, for: voice?.identifier ?? "")
                left.append(utterance)
                synthesizer.speak(utterance)   // right after the one before
                script.soundBegins()
                count += 1
            }
            // macOS may never say that it is done, such as when its speech service stops, and until then nobody would be listened to.
            let longest = Duration.seconds(5 + left.reduce(0) { $0 + $1.speechString.count } / 2)
            let limit = Task { try await Task.sleep(for: longest); tell.finish() }
            defer { limit.cancel() }
            var ids = said.makeAsyncIterator()
            while !left.isEmpty, let id = await ids.next() { left.removeAll { ObjectIdentifier($0) == id } }   // nothing to wait for after only an emoji
            if !left.isEmpty, !Task.isCancelled { synthesizer.stopSpeaking(at: .immediate) }
            try? await Task.sleep(for: Self.echoTail)
            guard !Task.isCancelled else { return }   // stopped, or a newer reply is playing
            playback = nil
            Voice.shared.setMuted(false)
        }
    }

    func stop() {
        waiting?.cancel()
        next?.script.end()
        (next, waiting) = (nil, nil)
        guard isSpeaking else { return }
        _ = NaturalVoice.pauseForSpeech()
        playback?.cancel()
        playback = nil
        script?.end()   // or the reading would wait for more
        script = nil
        synthesizer.stopSpeaking(at: .immediate)
        Voice.shared.setMuted(false)
    }

    /// Gets the chosen voice ready; otherwise the first reply starts late.
    func warmUp() {
        guard AppSettings.shared.speakReplies else { return }
        if NaturalVoice.id(chosen: AppSettings.shared.voiceID) != nil { Task { await NaturalVoice.shared.load() } }
        NaturalVoice.updateMandarin()
        let utterance = AVSpeechUtterance(string: "Ready")
        utterance.voice = Self.voice(chosen: AppSettings.shared.voiceID)
        synthesizer.write(utterance) { _ in }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finished = ObjectIdentifier(utterance)
        Task { @MainActor in self.onSaid?(finished) }
    }

    // MARK: Voices

    /// English voices apps may use, best first. macOS also lists Siri voices but won't load them, hence the check.
    static func voices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice) && AVSpeechSynthesisVoice(identifier: $0.identifier) != nil }
            .sorted { rank($0.quality, $0.language, $0.name) > rank($1.quality, $1.language, $1.name) }
    }

    /// Quality first, then US English, then Samantha, the clearest of the basic voices.
    nonisolated static func rank(_ quality: AVSpeechSynthesisVoiceQuality, _ language: String, _ name: String) -> Int {
        quality.rawValue * 4 + (language == "en-US" ? 2 : 0) + (name == "Samantha" ? 1 : 0)
    }

    static func voice(chosen id: String) -> AVSpeechSynthesisVoice? {
        (id.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: id)) ?? voices().first
    }

    static func label(_ voice: AVSpeechSynthesisVoice) -> String {
        let quality = switch voice.quality { case .premium: ", premium"; case .enhanced: ", enhanced"; default: "" }
        return "\(voice.name) (\(voice.language)\(quality))"
    }
}
