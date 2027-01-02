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
        // It opens the page while they still talk, which mustn't be the one in the browser of whoever runs this.
        Tools.standIn = { tool, args in opened.append("\(tool) \(args["url"] ?? "")"); return ToolResult(text: "ok") }
        defer { Tools.standIn = standIn; scene.end() }
        let phone = try scene.pair(), other = try scene.pair("Other"), sound = Self.sound(0.5)
        var words = "Open YouTube and then"
        scene.link.hear = { _ in words }
        var headers = ["X-Request-ID": UUID().uuidString, "X-Offset": "0", "X-Preview": "1", "Content-Type": "audio/x-jarvis-pcm"]
        func ask(_ offset: Int, _ token: String) async throws -> Answer { try await scene.ask("POST", "/v1/audio/whole", token, headers.merging(["X-Offset": "\(offset)", "Content-Type": "", "X-Preview": ""]) { $1 }) }
        #expect(try await scene.ask("POST", "/v1/audio", phone.token, headers, sound).status == 204)
        #expect(try await ask(16_000, phone.token).json["whole"] as? Bool == false)
        #expect(try await ask(8_000, phone.token).status == 409)   // about another pause
        #expect(try await ask(16_000, other.token).status == 409)
        words = "Open YouTube and then the third post."
        headers["X-Offset"] = "16000"
        #expect(try await scene.ask("POST", "/v1/audio", phone.token, headers, sound).status == 204)
        #expect(try await ask(32_000, phone.token).json["whole"] as? Bool == true)
        #expect(await AppControl.waitUntil(2) { !opened.isEmpty })
        try await scene.agent.finishOpening()   // none of it may still be under way without the stand-in
        #expect(opened == ["open_url https://www.youtube.com"] && scene.requests.isEmpty, "\(opened)")
    }

    @MainActor @Test func unfinishedSentencesAreNoticed() {
        for text in ["Open Instagram and", "open Instagram, and then", "Go to the third post,", "Search for…", "I want you to", "打开浏览器然后", "帮我把"] { #expect(!Voice.soundsWhole(text), "\(text)") }
        for text in ["", "Stop.", "Open Instagram.", "Summarize the third post", "turn it on", "What is on my screen?", "打开浏览器", "yes"] { #expect(Voice.soundsWhole(text), "\(text)") }
    }

    @MainActor @Test func opensWhatAPhoneRequestStartsWithWhileItGoesOn() async throws {
        let scene = try await PhoneScene()
        var opened: [String] = []
        let standIn = Tools.standIn
        Tools.standIn = { tool, args in opened.append("\(tool) \(args["name"] ?? args["url"] ?? "")"); return ToolResult(text: "ok") }
        defer { Tools.standIn = standIn; scene.end() }
        let phone = try scene.pair()
        let app = try #require(AppControl.installedName("Notes") ?? AppControl.installedName("Safari"))
        scene.link.hear = { $0.count > 20_000 ? "Open \(app), then make a haiku about rain" : "Open \(app)" }
        func send(_ headers: [String: String], _ seconds: Double) async throws { #expect(try await scene.ask("POST", "/v1/audio", phone.token, headers, Self.sound(seconds)).status == 204) }
        var headers = ["X-Request-ID": UUID().uuidString, "X-Offset": "0", "X-Preview": "0", "Content-Type": "audio/x-jarvis-pcm"]
        // The words so far may go on ("Notes from last week"), so it waits for more.
        try await send(headers, 1.1)
        try await Task.sleep(for: .milliseconds(80))
        #expect(opened.isEmpty)
        headers["X-Offset"] = "35200"
        try await send(headers, 1.1)
        for _ in 0..<40 where opened.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(opened == ["open_app \(app)"] && scene.requests.isEmpty && scene.agent.opened == [.openApp(app)])
        // The request itself doesn't open it a second time as something new, and nothing is left for the next one.
        headers["X-Offset"] = "70400"
        #expect(try await scene.ask("POST", "/v1/say", phone.token, headers).json["status"] as? String == "accepted")
        #expect(scene.requests == ["You: Open \(app), then make a haiku about rain"] && scene.agent.opened.isEmpty)
        scene.claudeReplies("Done.")

        // Somebody else's voice opens nothing.
        opened = []
        scene.link.words = { (try await $1($0), .someoneElse) }
        headers = headers.merging(["X-Request-ID": UUID().uuidString, "X-Offset": "0", "X-Preview": "1"]) { $1 }
        try await send(headers, 1.5)
        try await Task.sleep(for: .milliseconds(150))
        #expect(opened.isEmpty && scene.agent.opened.isEmpty)
    }

    @MainActor @Test func theMacTellsWhoTalksOverAPhonesReply() async throws {
        let scene = try await PhoneScene(voice: true)
        defer { scene.end() }
        let phone = try scene.pair()
        var words = "tell me a story"
        scene.link.hear = { _ in words }
        #expect(try await scene.say("tell me a story", phone.token).status == 200)
        scene.claudeReplies("The captain moved the meeting to three. Jarvis was a small cat.")
        let speech = try #require(try await scene.ask("GET", "/v1/state", phone.token).json["speech"] as? String), sound = Self.sound(0.5)
        func look(_ text: String, sure: Bool = true, named: Bool = false, over: String? = nil) async throws -> Bool? {
            words = text
            let headers = ["Content-Type": "audio/x-jarvis-pcm", "X-Speech": over ?? speech, "X-Sure": sure ? "1" : "0", "X-Named": named ? "1" : "0"]
            return try await scene.ask("POST", "/v1/overheard", phone.token, headers, sound).json["theirs"] as? Bool
        }
        func looks(_ texts: String..., sure: Bool = true, named: Bool = false, over: String? = nil) async throws -> [Bool?] {
            var all: [Bool?] = []
            for text in texts { all.append(try await look(text, sure: sure, named: named, over: over)) }
            return all
        }
        #expect(try await looks("the captain moved", "the meeting to three") == [false, false])   // its own words
        #expect(try await looks("Um.", "Um, um.", "Uhhh", "Uhhh") == [false, false, false, false])
        #expect(try await looks("wait") == [true])
        #expect(try await looks("stop", sure: false) == [true])
        #expect(try await looks("what about", "what about friday") == [false, true])   // twice words of their own
        #expect(try await looks("yeah", "what's the", "what's the time", sure: false) == [false, false, false])   // it doesn't know the room yet
        #expect(try await looks("open", "open my notes", "open my notes and write", sure: false, over: "first") == [false, false, true])   // but that is a sentence
        #expect(try await looks("open my notes", over: "another") == [false])   // a new reply begins anew
        // The phone thought it heard a name. Only the name counts, and once is enough.
        #expect(try await looks("yeah", "yeah", "jarvis was a small", "bye jarvis", named: true) == [false, false, false, true])
        // "Wait" has done what it was for. Anything more is a request.
        #expect(try await looks("wait") == [true])
        #expect(try await scene.say("wait", phone.token).json["status"] as? String == "quiet")
        #expect(try await scene.say("wait", phone.token).json["status"] as? String == "accepted" && scene.requests.count == 2)
        scene.link.words = { (try await $1($0), .unsure) }
        #expect(try await looks("wait", "hey jarvis") == [false, false])
        scene.link.words = { (try await $1($0), .someoneElse) }
        #expect(try await looks("what about friday", "what about friday", "stop") == [false, false, true])
        #expect(try await scene.ask("POST", "/v1/overheard", nil, [:], sound).status == 401)
    }

    @MainActor @Test func theRestOfARequestBelongsToItsBeginning() async throws {
        let scene = try await PhoneScene()
        defer { scene.end() }
        let phone = try scene.pair()
        var words = "make a haiku", notes: [String?] = []
        scene.link.hear = { _ in words }
        scene.agent.onNote = { notes.append($0) }
        defer { scene.agent.onNote = nil }
        func say(ago: Int) async throws {
            let headers = ["X-Request-ID": UUID().uuidString, "Content-Type": "audio/wav", "X-Spoken-Ago": "\(ago)", "X-By-Itself": "1"]
            #expect(try await scene.ask("POST", "/v1/say", phone.token, headers, Wave.file(Self.sound(1), rate: 16_000)).json["status"] as? String == "accepted")
        }
        try await say(ago: 4_000)
        words = "and send it to my notes"
        try await say(ago: 500)
        #expect(notes.count == 2 && notes[0] == nil && notes[1]?.contains("Said right after \"make a haiku\"") == true)
        // Somebody else who goes on is asking for something of their own.
        let usual = scene.link.words
        scene.link.words = { (try await $1($0), .guest("Mia")) }
        words = "and play some music"
        try await say(ago: 100)
        #expect(notes.count == 3 && notes[2]?.contains("Said right after") == false)
        scene.link.words = usual
        // Something said much later stands alone.
        words = "what's the weather"
        try await Task.sleep(for: .seconds(6.2))
        try await say(ago: 0)
        #expect(notes.count == 4 && notes[3] == nil)
    }
}

/// What the real speech recognition writes for sentences that stop in the middle, and how long it takes. Opt-in: AURAFALL_E2E=1 swift test --filter e2eWholeSentences
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1")) func e2eWholeSentences() async throws {
    #expect(await Dictation.shared.load())
    let whole = ["Open Instagram", "Open Instagram and summarize the third post", "What's the weather tomorrow", "Stop", "Turn it on", "Send Sam a message that I'm late", "Scroll down a little", "Open Notes and write down that the meeting is on Friday"]
    let cut = ["Open YouTube and then", "Go to YouTube and", "Send a message to", "Open Notes and write down that the", "I want you to go to my email and", "Search for flights from Boston to", "Open Chrome, then go to Instagram, and then"]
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
