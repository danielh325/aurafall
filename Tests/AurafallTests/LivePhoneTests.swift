import Foundation
import Testing
@testable import Aurafall

extension SharedAgentTests {
    @MainActor @Test func onlyFinalPhoneAudioMayAct() async throws {
        let scene = try await PhoneScene()
        let link = scene.link, previous = link.isCalledToo
        defer { link.isCalledToo = previous; scene.end() }
        let phone = try scene.pair(), other = try scene.pair("Other")
        var lengths: [Int] = []
        link.hear = { samples in
            lengths.append(samples.count)
            return samples.count == 8000 ? "make a haiku" : "make a haiku about rain"
        }
        link.isCalledToo = { true }
        #expect(try await scene.ask("POST", "/v1/called", phone.token).json["status"] as? String == "mac")
        #expect(lengths.isEmpty)
        let sound = Wave.bytes([Float](repeating: 0.1, count: 8000))
        var headers = ["X-Request-ID": UUID().uuidString, "X-Offset": "0", "X-Preview": "1", "Content-Type": "audio/x-jarvis-pcm"]
        #expect(try await scene.ask("POST", "/v1/audio", nil, headers, sound).status == 401)
        #expect(try await scene.ask("POST", "/v1/audio", phone.token, headers, sound).status == 204)
        try await Task.sleep(for: .milliseconds(50))
        #expect(lengths == [8000] && scene.requests.isEmpty)
        headers["X-Offset"] = "16000"
        #expect(try await scene.ask("POST", "/v1/say", other.token, headers).status == 409)
        #expect(try await scene.ask("POST", "/v1/say", phone.token, headers).status == 200)
        #expect(lengths == [8000] && scene.requests == ["You: make a haiku"])
        scene.claudeReplies("Done.")
        // Lost answer. The same ID with a complete WAV must return the first answer.
        headers["Content-Type"] = "audio/wav"
        #expect(try await scene.ask("POST", "/v1/say", phone.token, headers, Wave.file(sound, rate: 16000)).status == 200)
        #expect(scene.requests.count == 1)

        headers["X-Request-ID"] = UUID().uuidString
        headers["Content-Type"] = "audio/x-jarvis-pcm"
        headers["X-Offset"] = "0"
        #expect(try await scene.ask("POST", "/v1/audio", phone.token, headers, sound).status == 204)
        headers["X-Offset"] = "16002"
        #expect(try await scene.ask("POST", "/v1/say", phone.token, headers).status == 409)
        headers["X-Offset"] = "16000"
        #expect(try await scene.ask("POST", "/v1/say", phone.token, headers, sound).status == 200)
        #expect(lengths.last == 16000 && scene.requests.last == "You: make a haiku about rain")
        scene.claudeReplies("Done.")

        headers["X-Request-ID"] = UUID().uuidString
        headers["X-Offset"] = "0"
        #expect(try await scene.ask("POST", "/v1/audio", phone.token, headers, sound).status == 204)
        link.words = { (try await $1($0), .someoneElse) }
        headers["X-Offset"] = "16000"
        #expect(try await scene.ask("POST", "/v1/say", phone.token, headers).json["status"] as? String == "notYou")
        #expect(scene.requests.count == 2)
    }
}
