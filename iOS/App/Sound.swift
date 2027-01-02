import AudioToolbox
import AVFoundation
import Synchronization

/// The sound or the microphone belongs to something else, such as a phone call.
nonisolated struct SoundBusy: Error {}

/// Records and plays. Other apps pause or get quieter only while it does.
final class Sound {
    /// Whoever talked expects to hear the reply. Everything else keeps to the silent switch.
    enum Manner { case aloud, discreet }

    private enum Use: Equatable { case nothing, standby, recording, speaking(Manner) }

    /// While the button is held, only letting go ends the recording, not a pause to think.
    var isHeld = false
    /// Ends the recording, also if the microphone isn't on yet.
    var isFinished = false { didSet { if isFinished { microphone?.stop() } } }
    /// Something else took over the sound, or the headphones are gone.
    var onResume: (_ allowed: Bool) -> Void = { _ in }
    var onLoss: (_ toOther: Bool) -> Void = { _ in }
    /// Somebody has begun to say something and may go on.
    private(set) var isMidSentence = false
    /// The person talked through headphones or in the car, so the phone doesn't read the reply out to everyone if these are gone by then.
    var isPrivate = false
    /// How loud whoever said the name was, or 0. A TV or somebody further away is quieter and can't interrupt a reply.
    var caller = 0.0

    /// Music, a podcast or a video in another app.
    var othersPlay: Bool { AVAudioSession.sharedInstance().isOtherAudioPlaying }

    /// The user's quiet hours, set on the Mac and kept here because it can be out of reach.
    var quiet: Quiet? = saved("quiet") { didSet { if quiet != oldValue { save(quiet, as: "quiet") } } }
    var isQuiet: Bool { quiet?.isNow == true }
    /// After a goodbye, only what was just asked for is read out until then, not what comes of a task scheduled earlier.
    var isOverUntil: TimeInterval = 0
    var mayInterrupt: Bool { !isQuiet && !othersPlay && uptime() > isOverUntil }
    private var volume: Float { isQuiet ? 0.3 : 1 }

    private(set) var isInUse = false
    private var resting: Task<Void, Never>?
    private var microphone: Microphone?
    /// On since a reply began. The next recording goes on with it, so nothing that was said over the reply or right after it is lost.
    private var ahead: (microphone: Microphone, ear: Ear)?
    /// Somebody talked over the last reply, and what they say isn't recorded to the end yet.
    var isTalkedOver: Bool { ahead?.ear.isTheirs == true }
    private let talkOver = TalkOver()   // remembers how a reply sounds in this room

    init(center: NotificationCenter = .default) {
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let event = AVAudioSession.InterruptionType(rawValue: type) else { return }
            let hasBegun = event == .began
            let raw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated {
                guard let self else { return }
                if hasBegun { self.onLoss(true) }
                else {
                    if !self.isInUse { self.rest() }
                    self.onResume(AVAudioSession.InterruptionOptions(rawValue: raw).contains(.shouldResume))
                }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            guard reason == .oldDeviceUnavailable || reason == .newDeviceAvailable else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.talkOver.forget()   // everything sounds different there
                self.caller = 0
                // Not out loud for everyone; it can still be read in the app.
                if reason == .oldDeviceUnavailable, self.isInUse, self.microphone == nil, Self.isOutLoud { self.onLoss(false) }
            }
        }
    }

    private static var isOutLoud: Bool { AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker } }

    // MARK: Recording

    /// Records until the person stops talking or `isFinished`, from what they said over the last reply on. Nil if there was nothing to hear. The notes are for people who don't look at the phone.
    func record(withNotes: Bool, live: LiveAudio?, wake: WakePhrase? = nil, onLevel: (Double) -> Void) async throws -> [Int16]? {
        isMidSentence = false
        let isQuiet = isQuiet
        if withNotes && isQuiet {   // before the microphone is on, because iOS doesn't vibrate while it is
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            try await Task.sleep(for: .milliseconds(400))
        }
        try await take(wake != nil && live == nil ? .standby : .recording)
        defer { giveBack() }
        isPrivate = !Self.isOutLoud
        if wake == nil { closeEar() }
        if withNotes && !isQuiet { _ = await play(wav(tone(660, 880))) }
        let ear = ahead?.ear
        let microphone = if let ahead { ahead.microphone } else { try await Microphone.open() }
        self.microphone = microphone
        defer {
            microphone.stop()
            self.microphone = nil
            closeEar()
        }
        if isFinished { microphone.stop() }
        let samples = await listen(to: ear?.parts ?? microphone.parts, live, wake, onLevel)
        microphone.stop()
        try Task.checkCancellation()
        if withNotes && !isQuiet { _ = await play(wav(tone(880, 660))) }
        return samples
    }

    private func listen(to parts: AsyncStream<Heard>, _ live: LiveAudio?, _ wake: WakePhrase?, _ onLevel: (Double) -> Void) async -> [Int16]? {
        let frame = sampleRate * EndOfSpeech.frame / 1000
        var all: [Int16] = [], heard = 0, end = EndOfSpeech()
        var canUpload = wake == nil
        for await part in parts {
            all += part.samples
            while all.count - heard >= frame {
                let level = loudness(all[heard ..< heard + frame])
                heard += frame
                onLevel(level)
                end.patience = patience(live, wake)
                let verdict = end.hear(level)
                isMidSentence = end.heardSpeech
                wake?.append(all[heard - frame ..< heard])
                // Withhold short greetings and goodbyes until the local recognizer has classified them.
                if let wake, !canUpload, !wake.words.isEmpty, Greeting(wake.words) == .other {
                    canUpload = Greeting.canStream(samples: heard, quiet: end.quiet)
                }
                if canUpload { live?.write(all.prefix(heard), end: end) }
                switch verdict {
                case .listening: continue
                case _ where (isHeld || all.count - heard >= frame) && !end.isFull: continue   // what was said over a reply comes all at once, with the pauses in it
                case .finished: return Array(all.prefix(heard))   // the Mac takes a minute, but nothing beyond it
                case .nothing: return nil
                }
            }
        }
        return all.count > sampleRate / 2 ? all : nil   // less than half a second is a double press, not a request
    }

    /// How long a pause may last. What follows its name goes to the Mac only at the end, so the Mac can't judge that.
    private func patience(_ live: LiveAudio?, _ wake: WakePhrase?) -> Int {
        switch wake.map({ Greeting($0.words) }) {
        case .hello, .bye: EndOfSpeech.pause
        case .continuation: EndOfSpeech.unsure
        case .other, nil: live?.patience ?? EndOfSpeech.pause
        }
    }

    // MARK: Playing

    /// Plays the Mac's recording, or says `text` with the phone's own voice for `lang`.
    func say(_ text: String, _ recording: Data?, in lang: Lang, _ manner: Manner, begins: (String?) -> Void = { _ in }) async throws {
        try await take(.speaking(manner))
        defer { giveBack() }
        if isPrivate && Self.isOutLoud {
            try await Task.sleep(for: .milliseconds(400))   // headphones that are still there may take a moment
            if Self.isOutLoud { return }
        }
        begins(nil)
        if let recording, await play(recording) { return }
        let playing = Playing(volume)
        await playing.say(text, in: lang)
        withExtendedLifetime(playing) {}
    }

    private func play(_ recording: Data) async -> Bool {
        let playing = Playing(volume)
        defer { withExtendedLifetime(playing) {} }   // whatever plays doesn't hold on to it
        return await playing.play(recording)
    }

    // MARK: Whose sound it is

    private func take(_ use: Use) async throws {
        isInUse = true
        resting?.cancel()
        await resting?.value
        do {
            try Task.checkCancellation()
            if use == .recording, ahead != nil { return }   // it still is
            closeEar()
            try await Self.enter(use)
        } catch {
            giveBack()
            throw error is CancellationError ? error : SoundBusy()
        }
    }

    private func giveBack() {
        isInUse = false
        rest()
    }

    private func rest() {
        resting?.cancel()
        resting = Task {
            do {
                try await Task.sleep(for: .milliseconds(ahead == nil ? 300 : 2000))   // the next use often follows at once
                closeEar()
                try await Self.enter(.nothing)
            } catch {}   // in use again, or nobody's to give
        }
    }

    /// Who may talk over a reply: `isWanted` says whether anybody may, `judge` whether the words are theirs, and `stop` ends the reply for them.
    typealias Over = (isWanted: @MainActor () -> Bool, judge: Ear.Judge, stop: @MainActor () -> Void)

    /// Keeps the microphone on while a reply is read out. If that isn't possible, nobody can talk over it.
    private func openEar(_ over: Over) async {
        closeEar()
        async let isReady: Void = SpeechDetector.load()
        guard let microphone = try? await Microphone.open() else { return }
        await isReady
        guard over.isWanted(), !Task.isCancelled else { return microphone.stop() }   // hands-free may have ended meanwhile
        talkOver.begin()
        let ear = Ear(talkOver, caller: caller, judge: over.judge, stop: over.stop)
        ahead = (microphone, ear)
        Task {
            for await part in microphone.parts { ear.hear(part) }
            ear.finish()
        }
    }

    /// Nobody who talks over a reply is listened to any more.
    func closeEar() {
        ahead?.microphone.stop()
        ahead?.ear.close()
        ahead = nil
    }

    /// Takes long enough to be seen as a hitch, so not on the main thread.
    @concurrent nonisolated private static func enter(_ use: Use) async throws {
        let session = AVAudioSession.sharedInstance()
        switch use {
        case .nothing: try session.setActive(false, options: .notifyOthersOnDeactivation)
        case .standby, .recording:
            var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothHFP, .bluetoothHighQualityRecording]
            if case .standby = use { options.insert(.mixWithOthers) }
            do {
                try session.setCategory(.playAndRecord, mode: .default, options: options)   // the only mode with good sound from AirPods
                try session.setActive(true)
            } catch {   // from outside it may not be allowed to interrupt others, or Siri is only just letting go of the sound
                try await Task.sleep(for: .milliseconds(300))
                try session.setCategory(.playAndRecord, mode: .default, options: options.union(.duckOthers))
                try session.setActive(true)
            }
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        case .speaking(.aloud):
            try session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
            try session.setActive(true)
        case .speaking(.discreet):
            try session.setCategory(.ambient, mode: .default)
            try session.setActive(true)
        }
    }
}

/// The microphone, as 16-bit mono samples until `stop()`.
nonisolated private final class Microphone: @unchecked Sendable {   // after opening, everything but `out` is only used on the main thread
    let parts: AsyncStream<Heard>
    private let out: AsyncStream<Heard>.Continuation
    private var engine = AVAudioEngine()
    private var change: (any NSObjectProtocol)?

    @concurrent static func open() async throws -> Microphone { try Microphone() }

    private init() throws {
        (parts, out) = AsyncStream.makeStream()
        #if DEBUG
        if let file = ProcessInfo.processInfo.environment["JARVIS_HEARS"] {
            try play(file)
            return
        }
        #endif
        try start()
        change = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.restart() }   // the engine waits for this to return, so it can't be replaced in here
        }
    }

    @MainActor func stop() {
        if let change { NotificationCenter.default.removeObserver(change) }
        change = nil
        engine.stop()
        out.finish()
    }

    /// Headphones were connected or disconnected. The old engine may still think it has the format of the last ones, which would crash.
    @MainActor private func restart() {
        if change == nil { return }
        engine.stop()
        engine = AVAudioEngine()
        do { try start() } catch { stop() }
    }

    private func start() throws {
        let input = engine.inputNode, format = input.outputFormat(forBus: 0), resampler = Resampler()
        guard format.sampleRate > 0, format.channelCount > 0 else { throw SoundBusy() }
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [out] buffer, when in out.yield(resampler.heard(buffer, when)) }
        engine.prepare()
        do { try engine.start() }
        catch { throw SoundBusy() }   // the audio route can still belong to the call
    }

    #if DEBUG
    /// Tests don't talk: they "hear" a file of 16-bit samples, in the time it would take to say it.
    private func play(_ file: String) throws {
        let samples = try Data(contentsOf: URL(filePath: file)).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        Task { [out] in
            for start in stride(from: 0, to: .max, by: 1600) {
                try? await Task.sleep(for: .milliseconds(100))
                let part = samples.dropFirst(start).prefix(1600), at = AVAudioTime.seconds(forHostTime: mach_absolute_time()) - 0.1
                if case .terminated = out.yield(Heard(samples: part + [Int16](repeating: 0, count: 1600 - part.count), at: at)) { return }
            }
        }
    }
    #endif
}

/// Plays or says one thing to its end, or until the task is cancelled.
private final class Playing: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    private let (ended, end) = AsyncStream<Never>.makeStream()
    private let volume: Float

    init(_ volume: Float) { self.volume = volume }

    /// False if the phone can't play it.
    func play(_ recording: Data) async -> Bool {
        guard let player = try? AVAudioPlayer(data: recording) else { return false }
        player.delegate = self
        player.volume = volume
        guard player.play() else { return false }
        for await _ in ended {}
        player.stop()
        return true
    }

    func say(_ text: String, in lang: Lang) async {
        let isOther = lang == .en && text.unicodeScalars.contains { $0.value > 0x2FF && $0.properties.isAlphabetic }
        let language = lang == .zh ? "zh-CN" : isOther ? AVSpeechSynthesisVoice.currentLanguageCode() : "en-US"
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == language && !$0.voiceTraits.contains(.isNoveltyVoice) }
        let words = AVSpeechUtterance(string: text)
        words.volume = volume
        words.voice = voices.max { $0.quality.rawValue < $1.quality.rawValue }
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        synthesizer.speak(words)
        for await _ in ended {}
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func audioPlayerDidFinishPlaying(_: AVAudioPlayer, successfully _: Bool) { end.finish() }
    nonisolated func audioPlayerDecodeErrorDidOccur(_: AVAudioPlayer, error _: (any Error)?) { end.finish() }
    nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didFinish _: AVSpeechUtterance) { end.finish() }
    nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didCancel _: AVSpeechUtterance) { end.finish() }
}

extension Sound {
    /// Schedule each piece as soon as it arrives. A reconnect resumes at the first unscheduled byte.
    /// `begins` gets nil once there is sound, and the words of each sentence when it can be heard.
    /// With `over` people can talk over it, and the next recording begins with their words.
    func stream(_ id: String, from mac: Mac, lang: Lang, manner: Manner, over: Over? = nil,
                begins: @escaping @MainActor (String?) -> Void = { _ in }) async throws -> Bool {
        try await take(over == nil ? .speaking(manner) : .recording)
        defer { giveBack() }
        if isPrivate && Self.isOutLoud { return true }
        if let over { await openEar(over) }   // first, because it can change the sound's format, which would stop the player
        // Nobody is listened to any more if the user stopped the reply.
        defer { if Task.isCancelled, ahead?.ear.isTheirs != true { closeEar() } else { ahead?.ear.replyIsOver() } }
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1) else { return false }
        engine.attach(player)
        player.volume = volume
        engine.connect(player, to: engine.mainMixerNode, format: format)
        if ahead != nil { talkOver.follow(engine) }
        try engine.start()
        defer { player.stop(); engine.stop() }
        var offset = 0, rest = ""
        let queued = Mutex(0)
        for attempt in 0..<2 {
            do {
                rest = try await mac.speechParts(id, from: offset, says: { sentence in
                    guard let mark = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1) else { return }   // one silent sample, which is over when the sentence begins
                    mark.frameLength = 1
                    mark.floatChannelData?[0][0] = 0
                    player.scheduleBuffer(mark, completionCallbackType: .dataPlayedBack) { _ in Task { @MainActor in begins(sentence) } }
                }) { bytes in
                    try Task.checkCancellation()
                    let count = AVAudioFrameCount(bytes.count / 2)
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
                          let samples = buffer.floatChannelData?[0] else { throw SoundBusy() }
                    buffer.frameLength = count
                    bytes.withUnsafeBytes { raw in
                        for i in 0..<Int(count) { samples[i] = Float(raw.loadUnaligned(fromByteOffset: 2 * i, as: Int16.self)) / 32768 }
                    }
                    queued.withLock { $0 += 1 }
                    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
                        queued.withLock { $0 -= 1 }
                    }
                    if offset == 0 {
                        player.play()
                        begins(nil)
                    }
                    offset += bytes.count
                }
                break
            } catch {
                try Task.checkCancellation()
                if offset == 0 { return false }
                if attempt == 1 { break }
            }
        }
        let deadline = uptime() + Double(offset) / 48000 + 2
        while queued.withLock({ $0 > 0 }) && uptime() < deadline && engine.isRunning { try await Task.sleep(for: .milliseconds(25)) }
        if !rest.isEmpty {
            closeEar()   // the phone's own voice can't be taken out of what the microphone hears
            begins(nil)
            let playing = Playing(volume)
            await playing.say(rest, in: lang)
            withExtendedLifetime(playing) {}
        }
        return offset > 0 || !rest.isEmpty
    }
}
