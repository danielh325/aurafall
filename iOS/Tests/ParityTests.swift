import Foundation
@testable import Jarvis
import Testing

struct ParityTests {
    @Test func onlyAShortPossibleGreetingGetsASecondOpinion() {
        for phrase in ["hey jervis", "Hi Jarves!", "hay jarvis"] { #expect(Greeting.plausible(phrase)) }
        for phrase in ["", "hi", "hi there", "bye jarvis", "hi jarvis delete this", "yes", "tell me about jarvis"] {
            #expect(!Greeting.plausible(phrase))
        }
    }

    @Test func aSecondOpinionIsBoundedAndNeverACommand() async throws {
        let server = try await Server { _, n in .reply(200, n == 1 ? #"{"status":"yes"}"# : #"{"status":"notYou"}"#) }
        let mac = Mac(server.address, token: "secret")
        let samples = Array(repeating: Int16(1), count: sampleRate * 3)
        let first = try await mac.verifyGreeting(samples)
        let second = try await mac.verifyGreeting(samples)
        #expect(first && !second)
        #expect(server.requests.count == 2)
        for request in server.requests {
            #expect(request.path == "/v1/wake")
            #expect(request.body == wav(Array(samples.suffix(32000))))
            #expect(request.headers["x-nearly"] == "1")
            #expect(request.headers["x-answers"] == "1")
        }
    }

    @Test @MainActor func aFullQueueCanRecoverWithoutSkippingAudio() async throws {
        let server = try await Server { _, _ in .reply(200) }
        let live = LiveAudio(mac: Mac(server.address), lang: .en)
        defer { live.cancel() }
        var samples = [Int16](), end = EndOfSpeech()
        func feed(_ count: Int) {
            for i in 0..<count {
                let value = Int16(samples.count < 3840 ? 10 : i + 1400)
                samples += Array(repeating: value, count: 480)
                _ = end.hear(Double(value))
                live.write(samples[...], end: end)
            }
        }
        feed(56)   // no suspension, so all four queue slots fill
        for _ in 0..<200 where server.requests.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
        feed(1)
        for _ in 0..<200 where server.requests.count < 5 { try await Task.sleep(for: .milliseconds(10)) }
        let received = server.requests.reduce(into: Data()) { $0.append($1.body) }
        #expect(received.count == samples.count * 2)
        #expect(received == samples.withUnsafeBytes { Data($0) })
    }

    @Test func conversationUploadGateMatchesAndroid() {
        #expect(!Greeting.canStream(samples: 27199, quiet: 329))
        #expect(Greeting.canStream(samples: 27200, quiet: 0))
        #expect(Greeting.canStream(samples: 16000, quiet: 330))
        #expect(EndOfSpeech.pause == 600)
        #expect(EndOfSpeech.thinking == 2000)
    }

    @Test func standbyIsNotAnActiveRecordingOrApproval() {
        var ui = Ui(isConnected: true, handsFree: true)
        #expect(ui.activity?.step == .standby)
        ui.inConversation = true
        #expect(ui.activity?.step == .conversation)
        ui.state = MacState(phase: .confirming, confirm: Confirm(id: "a", what: "Secret"))
        #expect(ui.activity?.step == .approval)
        #expect(ui.activity?.status.contains("Secret") == false)
    }

    @Test func lessonsMustDistinguishPositiveAndNegativeExamples() throws {
        let one = Array(repeating: Int16(0), count: 3200)
        let a = one + (0..<12000).map { Int16(5000 * sin(Double($0) * 0.13)) } + one
        let b = one + (0..<12000).map { Int16(5000 * sin(Double($0) * 0.91)) } + one
        let good = try #require(PersonalWake.shape(a)), bad = try #require(PersonalWake.shape(b))
        #expect(PersonalWake.shape(one + one) == nil)
        #expect(PersonalWake(Array(repeating: good, count: 20)) == nil)
        let farewell = one + (0..<12000).map { Int16(5000 * sin(Double($0) * 0.45)) } + one
        let bye = try #require(PersonalWake.shape(farewell))
        let lessons = Array(repeating: good, count: 8) + Array(repeating: bye, count: 8) + Array(repeating: bad, count: 4)
        let profile = try #require(PersonalWake(lessons))
        #expect(profile.matches(farewell, goodbye: true))
        #expect(!profile.matches(farewell))
        #expect(!profile.matches(a, goodbye: true))
        #expect(Greeting("goodbye jarvis") == .bye)
        #expect(Greeting.plausible("bye jervis", goodbye: true))
        #expect(profile.matches(a))
        #expect(!profile.matches(b))
        #expect(!profile.matches([]))
    }
}
