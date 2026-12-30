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

    private static func sound(_ seconds: Double) -> Data { Wave.bytes([Float](repeating: 0.1, count: Int(seconds * 16_000))) }

    @MainActor @Test func aPhoneAsksWhetherTheSentenceIsWhole() async throws {
        let scene = try await PhoneScene(), standIn = Tools.standIn
        var opened: [String] = []
        // Nothing here may open a page in the browser of whoever runs this.
        Tools.standIn = { tool, args in opened.append("\(tool) \(args["url"] ?? "")"); return ToolResult(text: "ok") }
        defer { Tools.standIn = standIn; scene.end() }
        let phone = try scene.pair(), other = try scene.pair("Other"), sound = Self.sound(0.5)
        var words = "Open Instagram and then"
        scene.link.hear = { _ in words }
        var headers = ["X-Request-ID": UUID().uuidString, "X-Offset": "0", "X-Preview": "1", "Content-Type": "audio/x-jarvis-pcm"]
        func ask(_ offset: Int, _ token: String) async throws -> Answer { try await scene.ask("POST", "/v1/audio/whole", token, headers.merging(["X-Offset": "\(offset)", "Content-Type": "", "X-Preview": ""]) { $1 }) }
        #expect(try await scene.ask("POST", "/v1/audio", phone.token, headers, sound).status == 204)
        #expect(try await ask(16_000, phone.token).json["whole"] as? Bool == false)
        #expect(try await ask(8_000, phone.token).status == 409)   // about another pause
        #expect(try await ask(16_000, other.token).status == 409)
        words = "Open Instagram and then the third post."
        headers["X-Offset"] = "16000"
        #expect(try await scene.ask("POST", "/v1/audio", phone.token, headers, sound).status == 204)
        #expect(try await ask(32_000, phone.token).json["whole"] as? Bool == true)
        try await scene.agent.finishOpening()
        #expect(opened.isEmpty && scene.requests.isEmpty, "\(opened)")
    }

    @MainActor @Test func unfinishedSentencesAreNoticed() {
        for text in ["Open Instagram and", "open Instagram, and then", "Go to the third post,", "Search for…", "I want you to", "打开浏览器然后", "帮我把"] { #expect(!Voice.soundsWhole(text), "\(text)") }
        for text in ["", "Stop.", "Open Instagram.", "Summarize the third post", "turn it on", "What is on my screen?", "打开浏览器", "yes"] { #expect(Voice.soundsWhole(text), "\(text)") }
    }
}

/// What the real speech recognition writes for sentences that stop in the middle, and how long it takes. Opt-in: AURAFALL_E2E=1 swift test --filter e2eWholeSentences
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1")) func e2eWholeSentences() async throws {
    #expect(await Dictation.shared.load())
    let whole = ["Open Instagram", "Open Instagram and summarize the third post", "What's the weather tomorrow", "Stop", "Turn it on", "Send Sam a message that I'm late", "Scroll down a little", "Open Notes and write down that the meeting is on Friday"]
    let cut = ["Open Instagram and then", "Go to YouTube and", "Send a message to", "Open Notes and write down that the", "I want you to go to my email and", "Search for flights from Boston to", "Open Chrome, then go to Instagram, and then"]
    var right = [0, 0], times: [Double] = []
    for (i, texts) in [whole, cut].enumerated() {
        for text in texts {
            for voice in ["Samantha", "Daniel", "Rishi"] {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
                defer { try? FileManager.default.removeItem(at: file) }
                try Process.run(URL(fileURLWithPath: "/usr/bin/say"), arguments: ["-v", voice, "-o", file.path, "--data-format=LEI16@16000", text]).waitUntilExit()
                let samples = try #require(Wave.decode(Wave.file(try Data(contentsOf: file).dropFirst(4096), rate: 16_000))), start = Date()
                let heard = await Dictation.shared.transcribe(samples + [Float](repeating: 0, count: 2_900)) ?? "", isRight = Voice.soundsWhole(heard) == (i == 0)
                times.append(Date().timeIntervalSince(start))
                right[i] += isRight ? 1 : 0
                if !isRight { print("WHOLE wrong for \(text) [\(voice)]: \(heard)") }
            }
        }
    }
    print("WHOLE \(right[0]) of \(whole.count * 3) whole, \(right[1]) of \(cut.count * 3) cut, median \(times.sorted()[times.count / 2]) s, slowest \(times.max()!) s")
}
