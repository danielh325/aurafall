import AVFoundation
@testable import Jarvis
import Testing

struct AudioTests {
    @Test func writesAFileOtherProgramsCanRead() throws {
        let samples = (0 ..< 1600).map { Int16($0 * 20 - 16_000) }
        let file = URL.temporaryDirectory.appending(path: "\(UUID()).wav")
        try wav(samples).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let read = try AVAudioFile(forReading: file, commonFormat: .pcmFormatInt16, interleaved: true)
        #expect(read.fileFormat.sampleRate == 16_000)
        #expect(read.fileFormat.channelCount == 1)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: read.processingFormat, frameCapacity: 1600))
        try read.read(into: buffer)
        #expect(Array(UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength))) == samples)
    }

    /// Runs through (loudness, ms) and returns the verdict and when it came.
    private func listen(_ parts: [(Double, Int)]) -> (EndOfSpeech.Verdict, Int) {
        var end = EndOfSpeech(), time = 0, wobble = 0
        for (level, ms) in parts {
            for _ in 0 ..< ms / EndOfSpeech.frame {
                time += EndOfSpeech.frame
                wobble = (wobble * 7 + 3) % 61   // voices are never even; the same every time
                let verdict = end.hear(level * (0.7 + 0.6 * Double(wobble) / 61))
                if verdict != .listening { return (verdict, time) }
            }
        }
        return (.listening, time)
    }

    private let sentence = [(900.0, 900), (60, 90), (1200, 1200), (60, 120), (700, 600)]

    @Test func endsAfterAPause() {
        let (verdict, time) = listen([(20, 600)] + sentence + [(20, 5000)])
        #expect(verdict == .finished)
        #expect(time == 4110)
    }

    @Test func aShortPauseToThinkIsNotTheEnd() { #expect(listen([(20, 600), (900, 900), (20, 570), (900, 900)]).0 == .listening) }

    @Test func worksOnANoisyStreetAndWhenTalkingAtOnce() {
        #expect(listen([(250, 900), (2500, 900), (250, 90), (2500, 1500), (250, 3000)]).0 == .finished)
        #expect(listen(sentence + [(20, 3000)]).0 == .finished)
    }

    @Test func hearsQuietVoices() { #expect(listen([(12, 600), (140, 1200), (12, 3000)]).0 == .finished) }

    @Test func givesUpWhenNobodySpeaks() {
        let (verdict, time) = listen([(0, 300), (20, 20_000)])
        #expect(verdict == .nothing)
        #expect(EndOfSpeech.nothing ... EndOfSpeech.nothing + EndOfSpeech.frame ~= time)
        #expect(listen([(20, 900), (4000, 60), (20, 20_000)]).0 == .nothing)   // a knock
    }

    @Test func neverRecordsLongerThanAMinute() {
        let (verdict, time) = listen([(20, 600)] + (0 ..< 200).map { $0 % 2 == 0 ? (1500, 900) : (30, 300) })
        #expect(verdict == .finished)
        #expect(time == EndOfSpeech.longest)
    }
}

extension AudioTests {
    @Test func resumedSpeechInvalidatesThePreviewAndOnlyFinalSilenceIsTrimmed() async throws {
        let server = try await Server { _, _ in .reply(200) }
        let live = LiveAudio(mac: Mac(server.address), lang: .auto)
        defer { live.cancel() }
        var samples = [Int16](), end = EndOfSpeech()
        func frames(_ count: Int, level: Int16) async throws {
            for _ in 0..<count {
                samples += Array(repeating: level, count: 480)
                _ = end.hear(Double(level))
                live.write(samples[...], end: end)
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await frames(8, level: 10)
        try await frames(10, level: 900)
        try await frames(8, level: 10)
        try await frames(10, level: 1000)
        try await frames(20, level: 10)
        let request = live.finish(samples, confirm: nil)
        let size = (samples.count - 14 * 480) * 2
        #expect(request.body.count == 44 + size)
        #expect(request.uploaded == size)
        #expect(request.spokenAgo() >= 419)
        #expect(server.requests.filter { $0.headers["x-preview"] == "1" }.count == 2)
        #expect(server.requests.allSatisfy { $0.headers["x-request-id"] == request.id })
    }
}

extension AudioTests {
    @Test func uploadFailureDuringAPausePreservesTheRestOfTheSentence() async throws {
        let server = try await Server { _, _ in .hangUp }
        let live = LiveAudio(mac: Mac(server.address), lang: .en)
        var samples = [Int16](), end = EndOfSpeech()
        for level: Int16 in [10,10,10,10,10,10,900,900,900,900,900,10,10,10,10,10,10,1200] {
            if level == 1200 { live.cancel() }
            samples += Array(repeating: level, count: 480)
            _ = end.hear(Double(level))
            live.write(samples[...], end: end)
        }
        let request = live.finish(samples, confirm: nil)
        #expect(request.uploaded == 0 && request.body == wav(samples))
    }
}
