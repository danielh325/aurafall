import Speech

/// This iPhone can't recognize English by itself, or not right now.
nonisolated struct NoRecognition: Error {}

/// Only local recognition is allowed. Optional Mac verification runs separately, after recognition.
final class WakePhrase {
    private let recognizer: SFSpeechRecognizer
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?
    private(set) var words = ""
    private(set) var end = 0
    private(set) var failed = false
    /// Called while it seems to be the name, each time there are new words. The person may still be talking then.
    var onName: () -> Void = {}
    private var done = false
    private let completion = AsyncStream<Void>.makeStream()

    static var isAuthorized: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    static func authorize() async -> Bool {
        if isAuthorized { return true }
        return await withCheckedContinuation { continuation in
            // iOS answers on a thread of its own, where a closure of the main actor would crash.
            SFSpeechRecognizer.requestAuthorization { @Sendable status in continuation.resume(returning: status == .authorized) }
        }
    }

    init() throws {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { throw NoRecognition() }
        self.recognizer = recognizer
        #if DEBUG
        // Simulators can't load the speech model, so a test says which words were heard.
        if let words = ProcessInfo.processInfo.environment["JARVIS_WORDS"] {
            self.words = words
            return
        }
        #endif
        request.requiresOnDeviceRecognition = true
        request.contextualStrings = ["Hi Jarvis", "Hey Jarvis", "Bye Jarvis"]
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let segments = result?.bestTranscription.segments ?? []
            let words = segments.map { $0.substring.lowercased() }.joined(separator: " ")
            let end = segments.dropFirst().first.map { Int(($0.timestamp + $0.duration) * 1000) } ?? 0
            let final = result?.isFinal == true
            let unavailable = error != nil && (error as NSError?)?.code != 1110
            Task { @MainActor in
                guard let self else { return }
                if !words.isEmpty { self.words = words; self.end = end }
                if [Greeting.hello, .continuation].contains(Greeting(words)) { self.onName() }
                self.failed = unavailable
                self.done = final || error != nil
                if self.done { self.completion.continuation.finish() }
            }
        }
    }

    func append(_ samples: ArraySlice<Int16>) {
        let count = AVAudioFrameCount(samples.count)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate), channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let channel = buffer.int16ChannelData?[0] else { return }
        buffer.frameLength = count
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        request.append(buffer)
    }

    func finish() async {
        request.endAudio()
        guard !done, !Task.isCancelled else { return }
        let deadline = Task { [completion] in
            try? await Task.sleep(for: .milliseconds(300))
            completion.continuation.finish()
        }
        defer { deadline.cancel() }
        for await _ in completion.stream {}
    }

    func cancel() { onName = {}; completion.continuation.finish(); task?.cancel() }
}
