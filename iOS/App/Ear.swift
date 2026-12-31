import AVFoundation

/// A bit of what the microphone hears, and when that was by the clock the speakers go by too.
nonisolated struct Heard: Sendable {
    var samples: [Int16], at: TimeInterval

    fileprivate var sound: [Float] { samples.map { Float($0) / 32768 } }
}

/// Listens while a reply is read out. What somebody says over it or right after it goes to the next recording, from their first word on.
final class Ear {
    /// Whether the words are somebody's, or only what is left of the reply. `isSure`: it is known how a reply sounds in this room.
    typealias Judge = @MainActor (_ words: [Int16], _ isSure: Bool) async -> Bool

    /// For the next recording. Nothing comes before the reply is over or somebody talks over it.
    let parts: AsyncStream<Heard>
    private(set) var isTheirs = false

    private enum Stage { case reply, echo(Int), plain, closed }   // so many samples may still have some of the reply in them
    private var stage = Stage.reply
    private let out: AsyncStream<Heard>.Continuation
    private let talkOver: TalkOver, caller: Double, judge: Judge, stop: @MainActor () -> Void
    private var question: Task<Void, Never>?
    private var asked: [Float] = []   // the words in question and all that came after them
    private var recent: [Float] = []   // the last moment, without the reply
    private var around = 0.0   // how loud it was a moment ago, with the reply
    private var heard = 0, cleaned = 0, end: Int?   // samples

    // The limits are those of the Android app, in seconds.
    private static let near = 0.6, afterwards = 0.36, patience = 1.44, quiet = 0.25, onset = 0.3, echo = 0.4
    private static let frame = sampleRate * EndOfSpeech.frame / 1000   // samples
    private static func count(_ seconds: Double) -> Int { Int(seconds * Double(sampleRate)) }

    /// `caller`: how loud whoever said the name was. `stop` ends the reply, because somebody talks over it.
    init(_ talkOver: TalkOver, caller: Double = 0, judge: @escaping Judge, stop: @escaping @MainActor () -> Void) {
        (parts, out) = AsyncStream.makeStream()
        (self.talkOver, self.caller, self.judge, self.stop) = (talkOver, caller, judge, stop)
    }

    func hear(_ part: Heard) {
        switch stage {
        case .reply: hearOver(part)
        case .echo(let left):
            give(talkOver.hear(part.sound, at: part.at).sound)
            stage = .echo(left - part.samples.count)
            if left <= part.samples.count {
                give(talkOver.rest())
                stage = .plain
            }
        case .plain: out.yield(part)
        case .closed: break
        }
    }

    func replyIsOver() { end = end ?? heard }

    /// The microphone is off.
    func finish() {
        if case .echo = stage { give(talkOver.rest()) }
        close()
    }

    /// Nobody wants to know what else is said.
    func close() {
        question?.cancel()
        stage = .closed
        out.finish()
    }

    private func hearOver(_ part: Heard) {
        let (sound, isTalking) = talkOver.hear(part.sound, at: part.at)
        (heard, cleaned) = (heard + part.samples.count, cleaned + sound.count)
        if question != nil { asked += sound }
        recent = Array((recent + sound).suffix(Self.count(Self.near)))
        for start in stride(from: 0, to: part.samples.count, by: Self.frame) {
            around = max(loudness(part.samples[start...].prefix(Self.frame)), around * 0.97)
        }
        if let end, cleaned - end >= Self.count(Self.afterwards) {
            if isNear, talkOver.isStillTalking() { return goOn(with: talkOver.words()) }   // nothing of the reply is left, so nobody has to judge
            if question == nil, cleaned - end >= Self.count(Self.patience) || talkOver.alone().quiet >= Self.quiet {
                return goOn(with: recent.suffix(Self.count(Self.onset)))
            }
        }
        if isTalking, question == nil, isNear { ask() }
    }

    private func ask() {
        asked = talkOver.words()
        let words = whole(asked), isSure = talkOver.knowsTheRoom
        question = Task {
            let isTheirs = await judge(words, isSure)
            if Task.isCancelled { return }
            question = nil
            guard isTheirs else { return }
            self.isTheirs = true
            goOn(with: asked)
            stop()
        }
    }

    private func goOn(with words: some Sequence<Float>) {
        question?.cancel()
        question = nil
        stage = .echo(Self.count(Self.echo))
        give(words)
    }

    private func give(_ sound: some Sequence<Float>) { out.yield(Heard(samples: whole(sound), at: 0)) }

    /// There are words in what is left of the reply too, but they are much quieter than it was.
    private var isNear: Bool { voiceLevel(whole(recent)) >= max(EndOfSpeech.quietestSpeech, caller * 0.15, around * 0.06) }
}

nonisolated private func whole(_ sound: some Sequence<Float>) -> [Int16] { sound.map { Int16(max(-1, min(1, $0)) * 32767) } }

/// Makes 16 kHz mono sound of what a tap gets, whatever device that comes from. Each tap needs its own.
nonisolated final class Resampler: @unchecked Sendable {   // only its tap uses it, which is called once at a time
    private var last: AVAudioConverter?

    func heard(_ buffer: AVAudioPCMBuffer, _ when: AVAudioTime) -> Heard {
        var heard = Heard(samples: [], at: AVAudioTime.seconds(forHostTime: when.hostTime))
        guard let wanted = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate), channels: 1, interleaved: true) else { return heard }
        if last?.inputFormat != buffer.format { last = AVAudioConverter(from: buffer.format, to: wanted) }
        let room = AVAudioFrameCount(Double(buffer.frameLength) * wanted.sampleRate / buffer.format.sampleRate) + 64
        guard let converter = last, let converted = AVAudioPCMBuffer(pcmFormat: wanted, frameCapacity: room) else { return heard }
        nonisolated(unsafe) var next: AVAudioPCMBuffer? = buffer
        converter.convert(to: converted, error: nil) { _, status in
            defer { next = nil }
            status.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        if let first = converted.int16ChannelData?[0] { heard.samples = Array(UnsafeBufferPointer(start: first, count: Int(converted.frameLength))) }
        return heard
    }
}

nonisolated extension TalkOver {
    /// Tells it what `engine` plays.
    func follow(_ engine: AVAudioEngine) {
        let resampler = Resampler()
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [self] buffer, when in
            guard when.isHostTimeValid else { return }
            let part = resampler.heard(buffer, when)
            playing(part.sound, at: part.at)
        }
    }
}

nonisolated extension SpeechDetector {
    /// The first time takes long enough to be seen as a hitch, so not on the main thread.
    @concurrent static func load() async { prepare() }
}

// What the files shared with the Mac app take from others there.

nonisolated enum Dictation { static let sampleRate = 16_000.0 }

nonisolated enum AudioTap {
    static func level(_ samples: some Collection<Float>) -> Float { sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count))) }
}

nonisolated enum VoiceModel {
    static func file(_ name: String) -> URL {
        #if os(iOS)
        return Bundle.main.bundleURL.appending(path: "\(name).mlmodelc")
        #else   // tests without the app around them
        return URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Assets/\(name).mlmodelc")
        #endif
    }
}
