#if os(macOS)   // an iPhone can't write what its voices say into a file
import Accelerate
import AVFoundation
@testable import Jarvis
import Testing

/// Somebody talks while an iPhone reads out a reply, or right after it.
struct EarTests {
    /// Only a pause that is already over once the Mac has answered may be so long that it would end a recording.
    @Test(arguments: [(0.2, 0.25), (1.2, 0.5)]) func handsOnWhatIsSaidOverAReply(macAnswersAfter wait: Double, pause: Double) async throws {
        let room = try await Room(), silence = [Float](repeating: 0, count: Int(pause * Double(sampleRate)))
        let words = try await said("No wait") + silence + said("open Notes instead")
        let parts = await room.hear(words, from: 4, isTheirs: true, after: wait)
        let found = await place(of: words, in: parts), recording = recorded(parts)
        let stopped = try #require(room.stopped)
        #expect(stopped > 4 && stopped < 5 + wait)
        #expect(found.second > 0 && found.second < 0.5 && found.likeness > 0.8)
        #expect(recording.verdict == .finished)
        #expect(recording.seconds > found.second + Double(words.count) / Double(sampleRate) - 0.3)
    }

    @Test(arguments: [-0.3, 0.1, 0.8]) func handsOnAShortAnswerRightAfterAReply(second: Double) async throws {
        let room = try await Room(), word = try await said("Stop")
        let parts = await room.hear(word, from: Double(room.reply.count) / Double(sampleRate) + second, isTheirs: true)
        let found = await place(of: word, in: parts), recording = recorded(parts)
        #expect(found.second > 0 && found.likeness > 0.8)
        #expect(recording.verdict == .finished)
    }

    @Test func hearsNothingInAReplyNobodyTalksOver() async throws {
        let room = try await Room()
        let parts = await room.hear(), recording = recorded(parts)
        #expect(room.stopped == nil && recording.verdict == .nothing)
        #expect(parts.joined().suffix(sampleRate) == room.microphone.suffix(sampleRate))   // left as it is once the echo is gone
    }

    @Test func leavesSomebodyFarAwayAlone() async throws {
        let room = try await Room(), words = try await said("What about the meeting on Friday?")
        _ = await room.hear(words, from: 4, isTheirs: true)
        #expect(room.stopped != nil)
        _ = await room.hear(words, from: 4, loudness: 0.05, caller: voiceLevel(pcm(words)), isTheirs: true)
        #expect(room.stopped == nil)
    }

    /// What the next recording makes of it: how it ends, and after how many seconds. Like there, a pause only counts once nothing more is waiting.
    private func recorded(_ parts: [[Int16]]) -> (verdict: EndOfSpeech.Verdict, seconds: Double) {
        let frame = sampleRate * EndOfSpeech.frame / 1000
        var end = EndOfSpeech(), all: [Int16] = [], heard = 0, verdict = EndOfSpeech.Verdict.listening
        for part in parts where verdict == .listening {
            all += part
            while all.count - heard >= frame {
                verdict = end.hear(loudness(all[heard ..< heard + frame]))
                heard += frame
            }
        }
        return (verdict, Double(heard) / Double(sampleRate))
    }
}

/// Where an iPhone reads out a reply. It has done so there before, so it knows how that sounds.
private final class Room {
    let reply: [Float]
    private(set) var asked: [Double] = [], stopped: Double?   // seconds since the reply began
    private(set) var microphone: [Int16] = []
    private let talkOver = TalkOver()
    private var question: CheckedContinuation<Bool, Never>?
    private var now = 0.0, clock = 500.0

    init() async throws {
        reply = try await said("I moved the meeting to half past three and told Sam about it. The notes from this morning are in the shared folder, and the last build passed without any errors.", by: "Daniel")
        await SpeechDetector.load()
        _ = await hear()
    }

    /// What the next recording gets if somebody says `voice` from second `from` on. The Mac takes `wait` seconds to say whether `isTheirs`.
    func hear(_ voice: [Float] = [], from: Double = 0, loudness: Float = 0.4, caller: Double = 0, isTheirs: Bool = false, after wait: Double = 0.2) async -> [[Int16]] {
        (asked, stopped, microphone) = ([], nil, [])
        talkOver.begin()
        let ear = Ear(talkOver, caller: caller, judge: { [self] _, _ in
            asked.append(now)
            return await withCheckedContinuation { question = $0 }
        }, stop: { [self] in stopped = now })
        let begin = Int(from * Double(sampleRate)), size = 1600
        var played = reply + [Float](repeating: 0, count: 10 * sampleRate), echo = await throughTheRoom(played), isOver = false
        for start in stride(from: 0, to: played.count - size, by: size) {
            let part = start ..< start + size, time = clock + Double(start) / Double(sampleRate)
            now = Double(part.upperBound) / Double(sampleRate)
            let heard = pcm(part.map { echo[$0] + (voice.indices.contains($0 - begin) ? voice[$0 - begin] * loudness : 0) })
            microphone += heard
            talkOver.playing(Array(played[part]), at: time)
            ear.hear(Heard(samples: heard, at: time))
            await Task.yield()   // for the question
            if let last = asked.last, now - last >= wait { answer(isTheirs) }
            await Task.yield()
            if isOver { continue }
            if stopped != nil {
                played = played[..<part.upperBound] + [Float](repeating: 0, count: played.count - part.upperBound)
                echo = await throughTheRoom(played)
            }
            isOver = stopped != nil || part.upperBound >= reply.count
            if isOver { ear.replyIsOver() }
        }
        answer(false)
        ear.finish()
        clock += 100
        var parts: [[Int16]] = []
        for await part in ear.parts { parts.append(part.samples) }
        return parts
    }

    private func answer(_ isTheirs: Bool) {
        question?.resume(returning: isTheirs)
        question = nil
    }
}

nonisolated private func pcm(_ sound: [Float]) -> [Int16] { sound.map { Int16(max(-1, min(1, $0)) * 32767) } }

/// What the microphone gets of a reply: 45 ms late, distorted by small speakers and with the room's echo.
@concurrent nonisolated private func throughTheRoom(_ reply: [Float]) async -> [Float] {
    let tail = 3200, late = 720
    var seed: UInt32 = 7
    var response = (0 ..< tail).map { i -> Float in
        seed = seed &* 1_664_525 &+ 1_013_904_223
        return (Float(seed >> 16) / 32_768 - 1) * 0.08 * exp(-6.9 * Float(i) / Float(tail))
    }
    response[0] = 0.8
    let padded = [Float](repeating: 0, count: tail - 1 + late) + reply.map { tanh($0 / 2) * 2 }
    var out = [Float](repeating: 0, count: reply.count)
    vDSP_conv(padded, 1, response.reversed(), 1, &out, 1, vDSP_Length(reply.count), vDSP_Length(tail))
    return out.map { $0 + .random(in: -0.0005 ... 0.0005) }
}

/// Where in `parts` the words begin, in seconds, and how much of what is there they are, at most 1.
@concurrent nonisolated private func place(of words: [Float], in parts: [[Int16]]) async -> (second: Double, likeness: Float) {
    let before = [Float](repeating: 0, count: sampleRate)   // if the first word is missing, the rest begins too early
    let sound = before + parts.joined().map { Float($0) / 32768 } + [Float](repeating: 0, count: words.count + 3 * sampleRate)
    var products = [Float](repeating: 0, count: 4 * sampleRate)
    vDSP_conv(sound, 1, words, 1, &products, 1, vDSP_Length(products.count), vDSP_Length(words.count))
    let (at, best) = vDSP.indexOfMaximum(products), there = sound[Int(at)...].prefix(words.count)
    return (Double(at) / Double(sampleRate) - 1, best / sqrt(vDSP.sumOfSquares(there) * vDSP.sumOfSquares(words)))
}

/// Somebody says `text`. Nothing is played.
@concurrent nonisolated private func said(_ text: String, by voice: String = "Samantha") async throws -> [Float] {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: file) }
    try Process.run(URL(filePath: "/usr/bin/say"), arguments: ["-v", voice, "-o", file.path, "--data-format=LEI16@\(sampleRate)", text]).waitUntilExit()
    let sound = try AVAudioFile(forReading: file)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: sound.processingFormat, frameCapacity: AVAudioFrameCount(sound.length)))
    try sound.read(into: buffer)
    return Array(UnsafeBufferPointer(start: try #require(buffer.floatChannelData)[0], count: Int(buffer.frameLength)))
}
#endif
