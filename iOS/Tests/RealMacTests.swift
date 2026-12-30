import AVFoundation
import Foundation
@testable import Jarvis
import Testing

nonisolated private let environment = ProcessInfo.processInfo.environment

/// The app's own network code against the real Mac server, which `AURAFALL_E2E=1 swift test --filter e2eIOSApp` starts.
struct RealMacTests {
    @Test(.enabled(if: environment["AURAFALL_MAC"] != nil), .timeLimit(.minutes(3))) func understandsTheRealMacAndTheRealMacUnderstandsIt() async throws {
        let address = try #require(environment["AURAFALL_MAC"]), code = try #require(environment["AURAFALL_CODE"])
        let (token, name) = try await Mac(address).pair(code: code, name: "Test iPhone")
        #expect(name?.isEmpty == false)
        let thief = await #expect(throws: Refused.self) { try await Mac(address).pair(code: code, name: "Thief") }
        #expect(thief?.status == 403)

        let mac = Mac(address, token: token)
        var narrator = Narrator(), state: MacState?, said: [Line] = []
        let events = Task {
            try await mac.events {} show: {
                state = $0
                if let line = narrator.next($0) { said.append(line) }
            }
        }
        func until(_ isSo: () -> Bool) async throws { while !isSo() { try await Task.sleep(for: .milliseconds(20)) } }
        func next() async throws -> Line {
            try await until { !said.isEmpty }
            return said.removeFirst()
        }
        func ask(_ request: Request) async throws -> String? {
            narrator.sent()
            let answer = try await mac.say(request, within: 60)
            #expect(answer.status == "accepted")
            if let line = narrator.accepted(answer.heard) { said.append(line) }
            return answer.heard
        }
        try await until { state?.phase == .idle }

        // Typed, sent twice, done once, and answered with the Mac's own recording.
        let poem = Request(typed: "Write a short poem about the rain.")
        #expect(try await ask(poem) == "Write a short poem about the rain.")
        #expect(try await mac.say(poem, within: 60).status == "accepted")
        let reply = try await next()
        #expect(reply.text == "I wrote a short poem about the rain and put it in Notes.")
        let speech = try #require(reply.speech), recording = try await mac.speech(speech)
        #expect(recording.starts(with: Data("RIFF".utf8)))
        #expect(recording.count > 50_000)
        try await Task.sleep(for: .seconds(2))
        #expect(said.isEmpty)

        // In a pause, the Mac knows whether the sentence is whole.
        let sound = try spoken().withUnsafeBytes { Data($0) }, id = UUID().uuidString
        try await mac.audio(sound, id: id, lang: .en, offset: 0, preview: true)
        var isWhole: Bool?
        for _ in 0 ..< 20 where isWhole == nil { isWhole = try? await mac.isWhole(id, at: sound.count) }   // a busy Mac may need longer than the app waits
        #expect(isWhole == true)

        // What a microphone gets of a reply must not stop it, but what somebody says over it must. Most words only count once they are heard twice, so the app asks again.
        func areTheirs(_ words: [Int16]) async -> [Bool] {
            var looks: [Bool] = []
            for _ in 0 ..< 20 where looks.count < 2 {   // a busy Mac may need longer than the app waits
                if let judged = try? await mac.overheard(words, over: speech, lang: .en, isSure: true) { looks.append(judged) }
            }
            return looks
        }
        #expect(try await areTheirs(heard(recording)) == [false, false])
        #expect(try await areTheirs(spoken()).last == true)

        // Spoken, and only done after a yes.
        #expect(try await ask(Request(spoken: spoken()))?.contains("Sam") == true)
        #expect(try await next().text == "Send “Running late, start without me” to Sam? Say yes or no.")
        try await mac.confirm(#require(state?.confirm?.id), true, within: 10)
        #expect(try await next().text == "I told Sam you're running late.")

        // A question, and its answer.
        _ = try await ask(Request(typed: "Open the report"))
        #expect(try await next().text == "There are two reports. The one from May or the one from June?")
        _ = try await ask(Request(typed: "June"))
        #expect(try await next().text == "I opened the report. You said: June")

        // Stopped.
        _ = try await ask(Request(typed: "Something slow"))
        try await until { state?.isWorking == true }
        try await mac.stop(within: 10)
        try await until { state?.phase == .idle }

        // Something is done while the app is closed: a short look finds it, until it has been shown.
        _ = try await ask(Request(typed: "Something in the background"))
        #expect(try await next().text == "The tests are running.")
        events.cancel()
        let closed = Mac(address, token: token), news = await closed.news()
        #expect(news.map(\.text) == ["The tests passed."])
        try await closed.acknowledge(#require(news.first).id)
        #expect(await closed.news().isEmpty)

        try await mac.unpair()
        let removed = await #expect(throws: Refused.self) { try await mac.stop(within: 5) }
        #expect(removed?.status == 401)
    }

    /// What the microphone would deliver: a file of the Mac's own voice saying “Tell Sam I'm running late”.
    /// The Mac's recording, as a microphone gets it.
    private func heard(_ recording: Data) throws -> [Int16] {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try recording.write(to: file)
        let sound = try AVAudioFile(forReading: file)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: sound.processingFormat, frameCapacity: AVAudioFrameCount(sound.length)))
        try sound.read(into: buffer)
        return Resampler().heard(buffer, AVAudioTime(hostTime: 0)).samples
    }

    private func spoken() throws -> [Int16] {
        let file = try Data(contentsOf: URL(filePath: #require(environment["AURAFALL_SPEECH"])))
        let start = try #require(file.range(of: Data("data".utf8))).upperBound + 4
        return file[start...].withUnsafeBytes { bytes in (0 ..< bytes.count / 2).map { bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self) } }
    }
}
