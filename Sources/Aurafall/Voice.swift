import AVFoundation
import Speech

/// Streaming dictation: live partials from Apple's SpeechAnalyzer go into the bar; as soon as the
/// microphone goes quiet the whole utterance is re-transcribed with Parakeet and Claude gets a head start.
/// Speaking while the agent works sends a follow-up so the user can redirect it.
@MainActor
final class Voice {
    static let shared = Voice()

    /// How long a pause ends the request: short for a complete instant command, long when the sentence is clearly unfinished.
    static func pause(after text: String, instant: Bool) -> TimeInterval {
        if instant { return 0.35 }
        return unfinishedEndings.contains(words(text).last ?? "") ? unfinishedPause : 0.7
    }
    private static let unfinishedPause: TimeInterval = 1.8
    /// Quiet this long is worth transcribing and giving Claude a head start.
    private static let earlyPause: TimeInterval = 0.2
    /// Where it is never quiet, live text that has stopped changing for this long ends the request.
    private static let noisyPause: TimeInterval = 2.5

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }
    private static let unfinishedEndings: Set<String> = ["um", "uh", "er", "hmm", "and", "or", "but", "then", "so", "because", "the", "a", "an", "my", "to", "for", "of", "from", "with"]

    private let engine = AVAudioEngine()
    let tap = AudioTap()
    private var partials: PartialRecognizer?
    private var utterance = 0   // bumped per utterance so a finished recognizer's late results are ignored
    private var follower: Task<Void, Never>?   // waits for the end of the current request
    private var liveText = "", liveTextChanged = Date()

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
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [tap] buffer, _ in
            tap.ingest(buffer)
        }
        do {
            engine.prepare()
            try engine.start()
            session.micOn = true
        } catch {
            session.reply = "Couldn't start the microphone: \(error.localizedDescription)"
        }
    }

    /// Everything but the microphone itself.
    func prepare() async -> Bool {
        guard let recognizer = await makePartials() else { return false }
        Task { await Parakeet.shared.warmUp() }
        partials = recognizer
        tap.reset(sink: recognizer)
        return true
    }

    /// Ignores the microphone while Aurafall talks, so it never answers itself.
    func setMuted(_ muted: Bool) { tap.setMuted(muted) }

    func stop() {
        follower?.cancel()
        follower = nil
        Agent.shared.cancelEarly()
        if engine.isRunning { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        utterance += 1
        partials?.cancel()
        partials = nil
        tap.reset(sink: nil)
        Session.shared.micOn = false
    }

    /// Apple's new on-device SpeechTranscriber when its model is installed, else the older SFSpeechRecognizer.
    private func makePartials() async -> PartialRecognizer? {
        utterance += 1
        let id = utterance
        let onText: @Sendable (String) -> Void = { text in Task { @MainActor in Voice.shared.heard(text, utterance: id) } }
        if let analyzer = await AnalyzerPartials.make(onText: onText) { return analyzer }
        return SFPartials(onText: onText)
    }

    private func heard(_ text: String, utterance id: Int) {
        guard id == utterance, Session.shared.micOn else { return }
        let session = Session.shared
        session.input = text
        if Self.isStopCommand(text), session.isWorking {
            session.input = ""
            session.stop()
            return
        }
        guard AppSettings.shared.voiceAutoSend, !text.isEmpty else { return }
        if Self.words(text) != Self.words(liveText) { liveTextChanged = Date() }
        liveText = text
        guard follower == nil else { return }
        tap.keepEverything()
        follower = Task { await followRequest() }
    }

    /// Goes by the microphone, not the live text, which arrives in lumps up to a second after the words.
    /// The pause itself is used to transcribe and to let Claude begin; talking again takes that back.
    private func followRequest() async {
        var transcript: String?, transcribedAt: Date?
        while true {
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled else { return }
            if tap.quietTime < Self.earlyPause {
                if transcribedAt != nil {
                    (transcript, transcribedAt) = (nil, nil)
                    Agent.shared.cancelEarly()
                }
                if Date().timeIntervalSince(liveTextChanged) > Self.noisyPause { return await endRequest(nil) }
                continue
            }
            if transcribedAt == nil {
                let voiceEnd = tap.lastLoud
                Agent.shared.glanceAhead()
                let text = await Parakeet.shared.transcribe(tap.samplesSoFar())?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !Task.isCancelled else { return }
                guard tap.lastLoud == voiceEnd else {   // they went on talking
                    Agent.shared.cancelEarly()
                    continue
                }
                (transcript, transcribedAt) = (text, Date())
                if let text, Self.pause(after: text, instant: false) < Self.unfinishedPause { Session.shared.startEarly(text) }
            }
            // Without Parakeet the live text may still be missing the last words, so it never counts as an instant command.
            let instant = transcript.map { Session.shared.quickRoute($0) != nil } ?? false
            if tap.quietTime >= Self.pause(after: transcript ?? liveText, instant: instant) { return await endRequest(transcript) }
        }
    }

    /// Sends the finished request and starts listening afresh. Without a transcript, Apple's final text is used.
    private func endRequest(_ transcript: String?) async {
        utterance += 1   // late results for this request must not count towards the next
        let session = Session.shared, finished = partials, samples = tap.takeSamples(), live = liveText
        follower = nil
        liveText = ""
        let listening = Task {
            partials = await makePartials()
            tap.reset(sink: partials, keepSamples: true)
        }
        var text = transcript
        if text != nil { finished?.cancel() } else {
            text = await Parakeet.shared.transcribe(samples)
            if text == nil { text = await finished?.finish() } else { finished?.cancel() }
        }
        let heard = (text ?? live).trimmingCharacters(in: .whitespacesAndNewlines)
        guard session.micOn else { return }
        session.input = ""
        if Self.isStopCommand(heard), session.isWorking { session.stop() } else if heard.isEmpty { Agent.shared.cancelEarly() } else { session.submit(heard) }
        await listening.value
    }

    static func isStopCommand(_ text: String) -> Bool {
        text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) == "stop"
    }

    static func requestAuthorization() async -> Bool {
        let speech = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        return speech && mic
    }
}

/// Receives mic buffers on the audio thread: keeps a 16 kHz copy for Parakeet and feeds the live recognizer.
final class AudioTap: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var sink: PartialRecognizer?
    private var muted = false
    private var loudness: Float = 0
    private var lastLoudAt = Date.distantPast
    private var isWaiting = true   // nothing said yet, so old silence can go
    private static let waitingSamples = Int(Parakeet.sampleRate) * 8
    private static let quietShare: Float = 0.15, loudnessFade: Float = 0.998

    /// Seconds since the microphone last heard anything close to the speaker's own loudness.
    var quietTime: TimeInterval { Date().timeIntervalSince(lastLoud) }
    var lastLoud: Date { lock.withLock { lastLoudAt } }
    func keepEverything() { lock.withLock { isWaiting = false } }

    func setMuted(_ value: Bool) { lock.lock(); muted = value; lock.unlock() }

    func ingest(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); let skip = muted; lock.unlock()
        if skip { return }
        let resampled = Parakeet.resample(buffer)
        let level = sqrt(resampled.reduce(0) { $0 + $1 * $1 } / Float(max(1, resampled.count)))
        lock.lock()
        samples += resampled
        if isWaiting, samples.count > 2 * Self.waitingSamples { samples = Array(samples.suffix(Self.waitingSamples)) }
        loudness = max(level, loudness * Self.loudnessFade)
        if level > loudness * Self.quietShare { lastLoudAt = Date() }
        let sink = self.sink
        lock.unlock()
        sink?.append(buffer)
    }

    func samplesSoFar() -> [Float] { lock.withLock { samples } }

    func takeSamples() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let taken = samples
        samples = []
        isWaiting = true
        return taken
    }

    func reset(sink: PartialRecognizer?, keepSamples: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        self.sink = sink
        if !keepSamples { samples = [] }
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

    private init(analyzer: SpeechAnalyzer, format: AVAudioFormat, input: AsyncStream<AnalyzerInput>.Continuation, results: Task<String, Never>) {
        self.analyzer = analyzer; self.format = format; self.input = input; self.results = results
    }

    static func make(onText: @escaping @Sendable (String) -> Void) async -> AnalyzerPartials? {
        let locale = Locale(identifier: "en-US")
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
        guard let converted = Parakeet.convert(buffer, to: format) else { return }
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
