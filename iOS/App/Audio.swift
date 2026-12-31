import Foundation

nonisolated let sampleRate = 16_000

/// Puts a WAV header in front of 16-bit mono samples.
nonisolated func wav(_ samples: [Int16]) -> Data {
    let bytes = samples.count * 2
    var file = Data("RIFF".utf8)
    func add<T: FixedWidthInteger>(_ number: T) { withUnsafeBytes(of: number.littleEndian) { file.append(contentsOf: $0) } }
    add(UInt32(36 + bytes))
    file.append(Data("WAVEfmt ".utf8))
    add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(sampleRate)); add(UInt32(sampleRate * 2)); add(UInt16(2)); add(UInt16(16))
    file.append(Data("data".utf8))
    add(UInt32(bytes))
    samples.withUnsafeBytes { file.append(contentsOf: $0) }
    return file
}

nonisolated func loudness(_ samples: some Collection<Int16>) -> Double {
    samples.isEmpty ? 0 : (samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
}

/// How loud somebody talks: the loudest third of a second, so that pauses don't matter.
nonisolated func voiceLevel(_ samples: [Int16]) -> Double {
    let frame = sampleRate * EndOfSpeech.frame / 1000, loudest = 10
    let levels = stride(from: 0, to: samples.count, by: frame).map { loudness(samples[$0...].prefix(frame)) }
    return levels.sorted(by: >).prefix(loudest).reduce(0, +) / Double(loudest)
}

/// Tells from loudness alone when someone has finished talking: well above the background, then quiet again.
nonisolated struct EndOfSpeech {
    enum Verdict { case listening, finished, nothing }

    static let frame = 30
    static let longest = 60_000   // the Mac takes no longer recordings
    static let pause = 600, unsure = 1_000, thinking = 2_000   // after a whole sentence, while nobody knows, after “open Instagram and then”
    static let nothing = 7_000
    private static let shortestSpeech = 150
    private static let warmUp = 150
    private static let aboveBackground = 2.5
    static let quietestSpeech = 50.0

    private var background = 0.0
    private var total = 0
    private var speech = 0
    private(set) var quiet = 0
    /// How long a pause may last before it counts as the end.
    var patience = EndOfSpeech.pause
    var heardSpeech: Bool { speech >= Self.shortestSpeech }
    var isFull: Bool { total >= Self.longest }

    /// Takes the loudness of the next `frame` milliseconds.
    mutating func hear(_ loudness: Double) -> Verdict {
        total += Self.frame
        if total <= Self.warmUp { return .listening }   // microphones start with silence or a click
        // Follows the background down quickly and up slowly, so talking doesn't count as background but a passing bus soon does.
        let follows = background == 0 ? loudness : loudness < background ? background * 0.7 + loudness * 0.3 : background * 1.008
        background = max(follows, Self.quietestSpeech / Self.aboveBackground)
        if loudness > background * Self.aboveBackground {
            speech += Self.frame
            quiet = 0
        } else { quiet += Self.frame }
        let hasSpoken = speech >= Self.shortestSpeech
        if isFull { return hasSpoken ? .finished : .nothing }
        if hasSpoken { return quiet >= patience ? .finished : .listening }
        return total >= Self.nothing ? .nothing : .listening
    }
}

/// Two short notes with soft edges.
nonisolated func tone(_ first: Double, _ second: Double) -> [Int16] {
    let note = sampleRate * 90 / 1000
    return (0 ..< note * 2).map { i in
        let at = Double(i % note), t = at / Double(note)
        return Int16(sin(2 * .pi * (i < note ? first : second) * at / Double(sampleRate)) * sin(.pi * t) * (1 - t * 0.4) * 6_000)
    }
}

/// Keep the microphone independent of slow uploads. Only a final /say can trigger an action.
final class LiveAudio {
    private let id = UUID().uuidString
    private let mac: Mac, lang: Lang
    private var queued = 0, received = 0, previewAt = 0
    private var judged: (at: Int, isWhole: Bool)?   // what the Mac thinks of the words up to a pause, which was at this byte
    private let (parts, queue) = AsyncStream<(Data, Bool)>.makeStream(bufferingPolicy: .bufferingOldest(4))
    private var upload: Task<Void, Never>?, asking: Task<Void, Never>?

    init(mac: Mac, lang: Lang) {
        (self.mac, self.lang) = (mac, lang)
        upload = Task { [weak self, parts, id] in
            var offset = 0
            for await (data, preview) in parts {
                do { try await mac.audio(data, id: id, lang: lang, offset: offset, preview: preview) }
                catch { self?.cancel(); return }
                offset += data.count
                self?.received = offset
                if preview { self?.ask(at: offset) }
            }
        }
    }

    /// Not in line with the sound: that goes on while the Mac thinks.
    private func ask(at offset: Int) {
        guard mac.judges else { return }
        asking?.cancel()
        asking = Task { [weak self, mac, id] in
            if let isWhole = try? await mac.isWhole(id, at: offset) { self?.judged = (offset, isWhole) }
        }
    }

    /// How long this pause may last. The phone only hears that it is quiet, the Mac knows the words. An older Mac doesn't say.
    var patience: Int {
        guard mac.judges else { return EndOfSpeech.pause }
        guard let judged, judged.at == previewAt * 2 else { return EndOfSpeech.unsure }
        return judged.isWhole ? EndOfSpeech.pause : EndOfSpeech.thinking
    }

    func write(_ samples: ArraySlice<Int16>, end: EndOfSpeech) {
        // Even after an upload failure, resumed speech must invalidate the trim point for WAV fallback.
        if end.quiet == 0 { previewAt = 0 }
        guard upload != nil, end.heardSpeech else { return }
        let preview = end.quiet >= 180
        guard previewAt == 0, preview || samples.count - queued >= 3840 else { return }
        let bytes = samples.dropFirst(queued).withUnsafeBytes { Data($0) }
        guard bytes.count <= 96_000 else { return cancel() }
        switch queue.yield((bytes, preview)) {
        case .enqueued: break
        case .dropped:
            // bufferingOldest declined the newest chunk. Leave the offset unchanged:
            // the next frame retries those bytes together, without losing the stream.
            return
        case .terminated: return cancel()
        @unknown default: return cancel()
        }
        queued = samples.count
        if preview { previewAt = queued }
    }

    func finish(_ samples: [Int16], confirm: Confirm?) -> Request {
        cancel()
        let count = previewAt > 0 && previewAt <= samples.count ? previewAt : samples.count
        var request = Request(spoken: Array(samples.prefix(count)), confirm: confirm, lang: lang)
        request.id = id
        request.born -= Double(samples.count - count) / Double(sampleRate)
        if received == queued * 2 && queued <= count { request.uploaded = received }
        return request
    }

    func cancel() {
        queue.finish()
        upload?.cancel()
        upload = nil
        asking?.cancel()
    }
}

nonisolated enum Greeting: Equatable {
    case hello, continuation, bye, other

    init(_ words: String) {
        let parts = words.lowercased().split(whereSeparator: { !$0.isLetter })
        guard parts.count >= 2, parts[1] == "jarvis" else { self = .other; return }
        switch parts[0] {
        case "hi", "hey": self = parts.count == 2 ? .hello : .continuation
        case "bye", "buy", "by", "goodbye": self = parts.count == 2 ? .bye : .other
        default: self = .other
        }
    }
}

extension Greeting {
    /// A near match can prompt a second opinion, never a command.
    static func plausible(_ words: String, goodbye: Bool = false) -> Bool {
        let parts = words.lowercased().split(whereSeparator: { !$0.isLetter })
        let starts: [Substring] = goodbye ? ["bye", "buy", "by", "goodbye"] : ["hey", "hi", "hay", "high"]
        guard parts.count == 2, starts.contains(parts[0]) else { return false }
        return ["jarvis", "jervis", "jarvice", "jarviss", "jarvus", "jarves", "jarvys"].contains(parts[1])
    }

    static func canStream(samples: Int, quiet: Int) -> Bool {
        samples >= sampleRate * 17 / 10 || quiet >= 330
    }
}
