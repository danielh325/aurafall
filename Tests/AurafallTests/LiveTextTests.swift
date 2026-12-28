import AVFoundation
import Testing
@testable import Aurafall

@MainActor @Test func theLiveTextCatchesUpWithWhatWasSaidWithTheName() {
    #expect(Voice.catchingUp("open", hadName: true, with: "open Notes") == "open Notes")   // never less than before
    #expect(Voice.catchingUp("open Notes and write", hadName: true, with: "open Notes") == "open Notes and write")
    #expect(Voice.catchingUp("Hey Travis open Notes and write", hadName: false, with: "Open Notes") == "open Notes and write")   // its name was misheard
    #expect(Voice.catchingUp("Hey Travis", hadName: false, with: "open Notes") == "open Notes")
    #expect(Voice.catchingUp("scroll down", hadName: false, with: "") == "scroll down")
}

extension SharedAgentTests {
    /// What it understood stays until the reply is there, and never keeps the bar from being used.
    @MainActor @Test func whatItUnderstoodIsShown() async throws {
        let session = Session.shared, before = Session.heardAtLeast
        Session.heardAtLeast = 0.3
        defer { Session.heardAtLeast = before; (session.phase, session.input, session.reply) = (.idle, "", nil); session.stop() }
        (session.phase, session.input, session.reply) = (.thinking, "", nil)
        session.showHeard("Reply to Sam")
        #expect(session.heardText == "Reply to Sam" && session.input.isEmpty && session.hasSomethingToShow)
        try await Task.sleep(for: .milliseconds(700))
        #expect(session.heardText != nil)   // still at work
        session.reply = "Done."
        #expect(await AppControl.waitUntil(2) { session.heardText == nil })

        (session.phase, session.reply) = (.idle, nil)
        session.showHeard("Scroll down")   // no reply comes
        #expect(await AppControl.waitUntil(2) { session.heardText == nil })
        session.phase = .thinking
        session.showHeard("Open Notes")
        session.input = "and write"   // the next one
        #expect(await AppControl.waitUntil(2) { session.heardText == nil })
        session.input = ""
        session.showHeard("Open Notes")
        session.stop()
        #expect(session.heardText == nil)
    }

    /// Speech played into the microphone's path in real time: is it always shown, from its first word on, and never what somebody else says?
    /// Opt-in: AURAFALL_E2E=1 swift test --filter e2eSpokenWordsAreShown
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1")) func e2eSpokenWordsAreShown() async throws {
        let session = Session.shared, voice = Voice.shared, settings = AppSettings.shared, silent = try makeSilentClaude(), before = VoiceCheck.shared, check = try await ownersCheck()
        let mac = PretendMac(), path = settings.claudePath, locked = Voice.isScreenLocked, gone = Away.isUserGone
        Tools.standIn = { await mac.run($0, $1) }
        (settings.claudePath, Agent.sharesScreen, settings.speakReplies, settings.wakeByName, settings.wakeName) = (silent.path, false, false, true, "Jarvis")
        (Voice.isScreenLocked, Away.isUserGone) = ({ false }, { false })
        #expect(await Dictation.shared.load())
        defer {
            settings.wakeByName = false
            voice.stop(); Agent.shared.interrupt(); session.stop(); Agent.shared.interrupt()
            (VoiceCheck.shared, settings.onlyMyVoice, settings.claudePath, settings.speakReplies, Tools.standIn, Voice.isScreenLocked, Away.isUserGone) = (before, false, path, true, nil, locked, gone)
            try? FileManager.default.removeItem(at: silent)
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512
        let talker = try audio([("I went to the supermarket yesterday and they had no bread left, so we drove to the other one near the station", silence: 0)], by: "Fred").samples
        for (text, name, onlyMe, others) in [("Reply to Sam", true, true, false), ("What time is it", true, true, false), ("tell me about the meeting tomorrow", true, true, false), ("Reply to Sam", true, false, false),
                                             ("What time is it", false, true, false), ("Reply to Sam", false, true, true), ("Write a short note about the meeting tomorrow", false, true, true), ("Reply to Sam", true, true, true)] {
            (VoiceCheck.shared, settings.onlyMyVoice) = (onlyMe ? check : before, onlyMe)
            Agent.shared.interrupt(); session.stop(); Agent.shared.interrupt()
            (session.phase, session.transcript, session.input, session.reply) = (.idle, [], "", nil)
            if name { voice.waitForName() } else { #expect(await voice.prepare()); session.micOn = true }
            let sound = [Float](repeating: 0, count: 12_000) + (try audio([((name ? "Hey Jarvis, " : "") + text, silence: 3)], by: "Samantha").samples), began = Date()
            var live: [String] = [], heard: [String] = [], first: Double?
            for n in 0..<sound.count / frames {
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
                buffer.frameLength = AVAudioFrameCount(frames)
                for i in 0..<frames { let at = n * frames + i; buffer.floatChannelData![0][i] = sound[at] + (others && at < talker.count ? talker[at] * 0.35 : 0) + Float.random(in: -0.001...0.001) }
                voice.tap.ingest(buffer)
                if !session.input.isEmpty, live.last != session.input { live.append(session.input); first = first ?? Date().timeIntervalSince(began) - 0.5 }
                if let text = session.heardText, heard.last != text { heard.append(text); first = first ?? Date().timeIntervalSince(began) - 0.5 }
                try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 24_000 - Date().timeIntervalSince(began))))
            }
            let sent = session.transcript.last { $0.hasPrefix("You: ") }.map { String($0.dropFirst(5)) }
            print("SHOWN \(name ? "Hey Jarvis, " : "")\(text) | only me \(onlyMe), others \(others) | first \(first.map { String(format: "%.1f", $0) } ?? "never") | live \(live) | at the end \(heard) | sent \(sent ?? "-")")
            #expect(sent != nil && heard == [sent!], "\(text)")   // always, and what was really understood
            let start = Voice.words(text)[0].lowercased().prefix(4)   // "replied" for "reply": the live recognizer guesses more
            #expect(live.allSatisfy { $0.lowercased().hasPrefix(start) }, "\(live)")
            #expect((live + heard).allSatisfy { shown in !["supermarket", "bread", "yesterday", "station"].contains { shown.lowercased().contains($0) } }, "\(live)")
            #expect(session.input.isEmpty)   // or replies would not be read aloud
        }
    }
}
