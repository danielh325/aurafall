import AVFoundation
import Speech

/// Streaming dictation: live partials from Apple's SpeechAnalyzer go into the bar; after a short
/// pause the whole utterance is re-transcribed with Parakeet and sent.
/// Speaking while the agent works sends a follow-up so the user can redirect it.
@MainActor
final class Voice {
    static let shared = Voice()

    /// How long a pause ends the request: short for a complete instant command, long when the sentence is clearly unfinished.
    static func pause(after text: String, instant: Bool) -> TimeInterval {
        if instant { return 0.35 }
        let last = text.lowercased().split { !$0.isLetter && $0 != "'" }.last.map(String.init) ?? ""
        return unfinishedEndings.contains(last) ? 1.8 : 0.7
    }
    private static let unfinishedEndings: Set<String> = ["um", "uh", "er", "hmm", "and", "or", "but", "then", "so", "because", "the", "a", "an", "my", "to", "for", "of", "from", "with"]

    private let engine = AVAudioEngine()
    private let tap = AudioTap()
    private var partials: PartialRecognizer?
    private var utterance = 0   // bumped per utterance so a finished recognizer's late results are ignored
    private var silenceTimer: Task<Void, Never>?

    func toggle() {
        if Session.shared.micOn { stop() } else { Task { await start() } }
    }

    func start() async {
        let session = Session.shared
        guard await Self.requestAuthorization() else {
            session.reply = "Voice needs Microphone and Speech Recognition access in System Settings › Privacy & Security."
            return
        }
        guard let recognizer = await makePartials() else {
            session.reply = "Speech recognition isn't available right now."
            return
        }
        Task { await Parakeet.shared.warmUp() }
        partials = recognizer
        tap.reset(sink: recognizer)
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

    func stop() {
        silenceTimer?.cancel()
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
        silenceTimer?.cancel()
        guard AppSettings.shared.voiceAutoSend else { return }
        let instant = session.quickRoute(text) != nil
        silenceTimer = Task {
            try? await Task.sleep(for: .seconds(Self.pause(after: text, instant: instant)))
            guard !Task.isCancelled, Session.shared.micOn else { return }
            await self.endUtterance(lastPartial: text, instant: instant)
        }
    }

    /// Hands the finished utterance to Parakeet (falling back to Apple's final text) and starts listening afresh.
    /// An instant command is already understood, so it runs without the second transcription.
    private func endUtterance(lastPartial: String, instant: Bool) async {
        let finished = partials
        let samples = tap.takeSamples()
        if instant {
            Session.shared.input = ""
            Session.shared.submit(lastPartial)
            partials = await makePartials()
            tap.reset(sink: partials, keepSamples: true)
            finished?.cancel()
            return
        }
        // Both transcripts run while the next recognizer starts, so none of them waits for another.
        let parakeet = Task { await Parakeet.shared.transcribe(samples) }
        let apple = Task { await finished?.finish() }
        partials = await makePartials()
        tap.reset(sink: partials, keepSamples: true)
        var text = await parakeet.value
        if text == nil { text = await apple.value }
        let heard = text ?? lastPartial
        let session = Session.shared
        guard session.micOn else { return }
        if session.input == lastPartial { session.input = "" }
        if Self.isStopCommand(heard), session.isWorking { session.stop(); return }
        let trimmed = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { session.submit(trimmed) }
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

    func ingest(_ buffer: AVAudioPCMBuffer) {
        let resampled = Parakeet.resample(buffer)
        lock.lock(); samples += resampled; let sink = self.sink; lock.unlock()
        sink?.append(buffer)
    }

    func takeSamples() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let taken = samples
        samples = []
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
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        let status = await AssetInventory.status(forModules: [transcriber])
        // status() can report .supported even when installedLocales already has the model, so accept either.
        let installed = await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == "en-US" }
        guard status == .installed || installed else {
            NSLog("Freefall voice: SpeechTranscriber en-US model is \(status), not installed; using SFSpeechRecognizer for live text")
            return nil
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return nil }
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        do { try await analyzer.start(inputSequence: stream) } catch {
            NSLog("Freefall voice: SpeechAnalyzer failed to start: \(error)")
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
