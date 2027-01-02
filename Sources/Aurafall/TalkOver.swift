import Accelerate
import AVFoundation

/// Listens while Aurafall talks: takes the reply out of what the microphone hears and notices when somebody talks over it.
/// The iPhone app is built with this file, EchoCanceller.swift and SpeechDetector.swift too. What else they need there is in iOS/App/Ear.swift.
nonisolated final class TalkOver: @unchecked Sendable {
    /// 16 kHz sound and when it was played or heard.
    nonisolated struct Track {
        private(set) var start: TimeInterval = 0, samples: [Float] = []
        /// `early` still fits the canceller. After a part that came late, the next ones seem to come too early.
        private static let inexact = 160, early = 3_200, gone = Int(Dictation.sampleRate)   // samples
        var end: TimeInterval { start + Double(samples.count) / Dictation.sampleRate }

        /// The clocks of two devices differ a little, and the canceller gets used to that. Moving the sound each time it would not.
        mutating func add(_ new: [Float], at time: TimeInterval) {
            let gap = samples.isEmpty ? Self.gone : Int(((time - end) * Dictation.sampleRate).rounded())
            if gap >= Self.gone || gap < -Self.early { (start, samples) = (time, new) } else {
                samples += [Float](repeating: 0, count: gap > Self.inexact ? gap : 0) + new
            }
        }
        /// Silence where there is nothing.
        func part(at time: TimeInterval, count: Int) -> [Float] {
            let first = Int(((time - start) * Dictation.sampleRate).rounded())
            return (first..<first + count).map { samples.indices.contains($0) ? samples[$0] : 0 }
        }
        mutating func forget(before time: TimeInterval) {
            let old = min(samples.count, max(0, Int(((time - start) * Dictation.sampleRate).rounded())))
            samples.removeFirst(old)
            start += Double(old) / Dictation.sampleRate
        }
    }

    private static let block = EchoCanceller.block, blockTime = Double(block) / Dictation.sampleRate
    /// The speakers' sound is known a little before the microphone hears it. If it still isn't after this long, nothing was playing.
    private static let patience: TimeInterval = 0.25
    /// So many of the latest blocks (16 ms each) have to be a voice. Then it is looked at again after that many more.
    private static let voiced = 10, latest = 16, again = 20
    private static let kept = 500, breath = 25, onset = 19, learning = 190   // blocks: 8 s, 0.4 s, 0.3 s, 3 s

    private let lock = NSLock()
    private var canceller = EchoCanceller(), detector = SpeechDetector()
    private var played = Track(), heard = Track()
    private var clean: [(sound: [Float], isVoice: Bool, residualPower: Float)] = [], sinceLook = again, began = 0   // where in `clean` somebody began to talk
    private var recentInput: [Float] = []   // at most the same 256 ms as the speech check
    private var dropped = 0   // blocks before the retained window, for streaming speaker separation
    private var learned = 0   // blocks of a reply heard in this room
    private var silent = 0    // blocks since the speakers last played anything
    private static let echoGone = 24   // blocks: the canceller too expects echo up to 0.38 s late

    /// What the speakers play.
    func playing(_ samples: [Float], at time: TimeInterval) { lock.withLock { played.add(samples, at: time - Self.margin) } }
    /// A sound that seemed to come after its own echo couldn't be taken out, and clocks aren't exact.
    private static let margin: TimeInterval = 0.03

    /// What the microphone hears. Returns it without the reply, up to `patience` later, and whether somebody seems to talk.
    func hear(_ samples: [Float], at time: TimeInterval) -> (sound: [Float], isTalking: Bool) {
        lock.withLock {
            heard.add(samples, at: time)
            var sound: [Float] = [], isTalking = false
            while heard.samples.count >= Self.block, played.end >= heard.start + Self.blockTime || heard.end - heard.start > Self.patience {
                let playing = played.part(at: heard.start, count: Self.block)
                let input = heard.samples.prefix(Self.block)
                let (next, damped) = canceller.clean(input, playing: playing[...])
                if AudioTap.level(playing) > Self.audible { (learned, silent) = (learned + 1, 0) } else { silent += 1 }
                detector.hear(damped)
                clean.append((next, detector.hearsVoice, vDSP.meanSquare(damped)))
                recentInput += input
                heard.forget(before: heard.start + Self.blockTime)
                sound += next
                sinceLook += 1
                if sinceLook >= Self.again, hasVoice { (sinceLook, isTalking, began) = (0, true, beginning()) }
            }
            recentInput.removeFirst(max(0, recentInput.count - Self.latest * Self.block))
            played.forget(before: heard.start - 1)
            let old = max(0, clean.count - Self.kept)
            clean.removeFirst(old)
            dropped += old
            began = max(0, began - old)
            return (sound, isTalking)
        }
    }

    private var hasVoice: Bool { clean.suffix(Self.latest).filter(\.isVoice).count >= Self.voiced }

    /// Sustained speech that survives echo suppression is evidence for an interruption.
    /// A loud echo can survive too, especially when the volume changes. Compare the microphone
    /// with the actual playback over the range of possible speaker delays.
    var hasClearSpeech: Bool {
        let delays = Self.echoGone * Self.block
        let signal: (input: [Float], playback: [Float])? = lock.withLock {
            let recent = clean.suffix(Self.latest)
            guard hasVoice, recent.count(where: { $0.isVoice && $0.residualPower > Self.audible * Self.audible }) >= 6 else { return nil }
            let residual = recent.reduce(Float.zero) { $0 + $1.residualPower } / Float(recent.count)
            guard residual > vDSP.meanSquare(recentInput) * 0.12 * 0.12 else { return nil }
            let count = recentInput.count + delays
            return (recentInput, played.part(at: heard.start - Double(count) / Dictation.sampleRate, count: count))
        }
        guard let (input, playback) = signal else { return false }
        return !Self.isEcho(input, of: playback)
    }

    /// Normalized cross-correlation, independent of the speaker volume. Run outside the audio lock.
    private static func isEcho(_ input: [Float], of playback: [Float]) -> Bool {
        let offsets = playback.count - input.count + 1
        var products = [Float](repeating: 0, count: offsets)
        vDSP_conv(playback, 1, input, 1, &products, 1, vDSP_Length(offsets), vDSP_Length(input.count))
        let threshold = vDSP.sumOfSquares(input) * 0.72 * 0.72
        var energy = vDSP.sumOfSquares(playback.prefix(input.count))
        for i in products.indices {
            if i > 0 {
                let first = playback[i - 1], last = playback[i - 1 + input.count]
                energy += last * last - first * first
            }
            if products[i] * products[i] > threshold * max(energy, 0.01) { return true }
        }
        return false
    }

    private func beginning() -> Int {
        var first = clean.count, silence = 0
        for i in clean.indices.reversed() where silence <= Self.breath {
            if clean[i].isVoice { (first, silence) = (i, 0) } else { silence += 1 }
        }
        return max(0, first - Self.onset)
    }

    /// Re-check just the last 1.28 s. A long reply may have left several seconds
    /// of residual echo that would dominate both the transcript and the voice match.
    func recentWords() -> (sound: [Float], start: Int) {
        lock.withLock {
            let first = max(began, clean.count - 80)
            return (clean[first...].flatMap(\.sound), (dropped + first) * Self.block)
        }
    }
    /// Everything since somebody began to talk, without the reply.
    func words() -> [Float] { lock.withLock { clean[began...].flatMap(\.sound) } }
    /// Whether somebody is talking at this moment. If so, `words()` begin where they did.
    func isStillTalking() -> Bool {
        lock.withLock {
            if hasVoice { began = beginning() }
            return hasVoice
        }
    }
    /// What was heard since the reply was paused and its echo has gone, so nothing of it is left in there: for how long somebody spoke, and how long they have been quiet.
    func alone() -> (sound: [Float], voice: TimeInterval, quiet: TimeInterval) {
        lock.withLock {
            let part = clean.suffix(max(0, silent - Self.echoGone))
            return (part.flatMap(\.sound), Double(part.count(where: \.isVoice)) * Self.blockTime, Double(part.reversed().prefix { !$0.isVoice }.count) * Self.blockTime)
        }
    }
    /// The reply was over before the last moment. If that is quiet, nothing earlier counts as somebody's words. Returns whether it isn't.
    func endsInWords(_ seconds: TimeInterval) -> Bool {
        lock.withLock {
            let start = max(0, clean.count - Int(max(0, seconds - Double(heard.samples.count) / Dictation.sampleRate) / Self.blockTime))   // some of it still waits in `heard`
            if AudioTap.level(clean[start...].flatMap(\.sound) + heard.samples) > Self.audible { return true }
            began = start
            return false
        }
    }
    /// The end of the recording, which was still waiting for what the speakers play.
    func rest() -> [Float] { lock.withLock { defer { heard = Track() }; return heard.samples } }

    /// A new reply. How the sound gets from the speakers to the microphone is remembered.
    func begin() {
        lock.withLock {
            canceller.begin()
            dropped = 0
            recentInput.removeAll(keepingCapacity: true)
            (clean, played, heard, detector, sinceLook, began, silent) = ([], Track(), Track(), SpeechDetector(), Self.again, 0, 0)
        }
    }
    /// Another microphone or other speakers.
    func forget() { lock.withLock { (canceller, learned) = (EchoCanceller(), 0) } }
    /// Until then much of the reply is left in the sound, and can be taken for somebody's words.
    var knowsTheRoom: Bool { lock.withLock { learned >= Self.learning } }
    private static let audible: Float = 0.003

    /// Tells somebody's words from what is left of the reply. Speech recognition finds words in that too, but other ones each time it looks.
    /// Measured on 89 laptops and phones that played speech for 16 s: one look would stop 30 of them for nothing, two that agree 7.
    struct Interruption {
        private var before: Set<String> = [], wasTheirs = false, lookedAt = Date.distantPast   // `before`: words the reply doesn't have
        /// Also in a room it doesn't know yet, a sentence with several words of their own that is heard twice. A phone begins anew whenever its app does.
        var countsSentences = false
        private var unsure: Set<String> = []
        /// What people begin with when they interrupt. The leftovers hardly ever do. Chinese comes character by character.
        private static let atOnce: Set<String> = ["stop", "wait", "no", "nope", "hold", "hey", "enough", "be", "quiet", "shut", "等", "别"], still: TimeInterval = 1

        // Repeated "um" is stable across recognizer updates too. Exclude it from
        // the evidence, while leaving the original audio for the next request.
        static func meaningful(_ words: [String]) -> [String] {
            words.filter { $0.wholeMatch(of: #/u+m+|u+h+|e+r+m*|a+h+|o+h+|h*m+|m+h+m+|uhhuh|huh|嗯|呃|啊/#) == nil }
        }

        /// `isSure`: it knows how the reply sounds in this room. Before that, only what begins with a word like "stop" or "wait" counts.
        /// `begun`: when this look began. A slow Mac needs over a second for one, which says nothing about the pause between two.
        mutating func isReal(_ words: [String], over reply: [String], isStop: Bool, isSure: Bool, begun: Date? = nil, at now: Date = Date()) -> Bool {
            let words = Self.meaningful(words)
            let new = Set(words).subtracting(reply), isTheirs = Self.areTheirs(words, over: reply)
            if isTheirs, isStop || Self.atOnce.contains(words[0]) { return true }
            // People often talk about the reply ("What about the meeting on Friday?"), so one word of their own is enough if it is heard twice.
            let isSaidStill = isRecent(at: begun ?? now) && (!before.isDisjoint(with: new) || countsSentences && new.count >= 3 && unsure.intersection(new).count >= 2)
            unsure = isSure ? [] : new
            (before, wasTheirs, lookedAt) = (isSure ? new : [], isTheirs && isSure, now)
            return isSaidStill
        }
        /// At least half of them aren't in the reply.
        static func areTheirs(_ words: [String], over reply: [String]) -> Bool {
            let said = Set(words), new = said.subtracting(reply)
            return !new.isEmpty && new.count * 2 >= said.count
        }
        /// "Wait" or "hold on" can be over before the reply is silent. If there were more words, some would still be heard then, so those are only what is left of the reply.
        static func isBrief(_ words: [String]) -> Bool { words.count <= 3 && words.first.map(atOnce.contains) == true }
        /// Seen once, a moment ago.
        func isLikely(at now: Date = Date()) -> Bool { wasTheirs && isRecent(at: now) }
        private func isRecent(at now: Date) -> Bool { now.timeIntervalSince(lookedAt) < Self.still }
    }
}
