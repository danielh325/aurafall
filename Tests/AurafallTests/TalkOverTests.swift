import Accelerate
import AVFoundation
import Testing
@testable import Aurafall

/// What the microphone gets of a reply: 45 ms late, distorted by small speakers and with the room's echo.
private func throughTheRoom(_ reply: [Float]) -> [Float] {
    let tail = 3200, late = 720
    var seed: UInt32 = 7
    var response = (0..<tail).map { i -> Float in
        seed = seed &* 1_664_525 &+ 1_013_904_223
        return (Float(seed >> 16) / 32_768 - 1) * 0.08 * exp(-6.9 * Float(i) / Float(tail))
    }
    response[0] = 0.8
    let distorted = reply.map { tanh($0 / 2) * 2 }, padded = [Float](repeating: 0, count: tail - 1 + late) + distorted
    var out = [Float](repeating: 0, count: reply.count)
    vDSP_conv(padded, 1, response.reversed(), 1, &out, 1, vDSP_Length(reply.count), vDSP_Length(tail))
    return out.map { $0 + .random(in: -0.0005...0.0005) }
}
private let reply = "I moved the meeting to half past three and told Sam about it. The notes from this morning are in the shared folder, and the last build passed without any errors."
private func loudness(_ x: ArraySlice<Float>) -> Float { 10 * log10(vDSP.meanSquare(x) + 1e-12) }

@Test func hearsPeopleTalkOverAReplyButNotTheReply() throws {
    // The microphone is open before the reply begins.
    let played = [Float](repeating: 0, count: 8000) + (try spoken(reply, by: "Daniel")), echo = throughTheRoom(played), voice = try spoken("No wait, open Notes instead", by: "Samantha").map { $0 * 0.6 }
    let second = 16_000, begins = 5 * second, part = 1600
    #expect(played.count > 7 * second)
    let ear = TalkOver()
    #expect(!ear.knowsTheRoom)
    for (n, talks) in [false, false, true].enumerated() {
        ear.begin()
        var clean: [Float] = [], noticed: [Double] = [], pauses: [Double] = []
        for at in stride(from: 0, to: 8 * second, by: part) {
            let time = 500 + 60 * Double(n) + Double(at) / 16_000
            let mic = (at..<at + part).map { i in (echo.indices.contains(i) ? echo[i] : 0) + (talks && voice.indices.contains(i - begins) ? voice[i - begins] : 0) }
            // The microphone's part sometimes arrives before what was played meanwhile.
            let known = Array(played[min(played.count, at)..<min(played.count, at + part)])
            if at % (2 * part) == 0 { ear.playing(known, at: time) }
            let (sound, isTalking) = ear.hear(mic, at: time)
            if at % (2 * part) != 0 { ear.playing(known, at: time) }
            clean += sound
            if isTalking {
                let seconds = Double(at + part) / 16_000
                noticed.append(seconds)
                if ear.hasClearSpeech { pauses.append(seconds) }
            }
        }
        #expect(clean.count > 8 * second - 5000)
        // It takes a few seconds to learn how the room sounds, but only once.
        #expect(loudness(echo[(3 * second)..<begins]) - loudness(clean[(3 * second)..<begins]) > (n == 0 ? 10 : 20))
        #expect(ear.knowsTheRoom)
        // For a moment the rest can still sound like a voice. Then the words tell, see `theReplyItselfIsNobodyTalking`.
        #expect(n == 0 || noticed.filter { $0 <= 5 }.count <= 4, "\(noticed)")
        #expect(pauses.allSatisfy { talks && $0 > 5 }, "Echo alone would pause at \(pauses)")
        if talks {
            #expect(pauses.contains { $0 < 6.2 }, "\(pauses)")
            #expect(noticed.contains { $0 > 5 && $0 < 6.2 }, "\(noticed)")
            #expect(ear.words().count > voice.count / 2)
        }
    }
}

@Test func aLoudEchoWithClicksDoesNotPauseTheReply() throws {
    let played = try spoken("The notes from this morning are in the shared folder, and the last build passed without any errors.", by: "Karen")
    let echo = throughTheRoom(played), ear = TalkOver(), part = 1600
    ear.begin()
    for at in stride(from: 0, to: played.count - part, by: part) {
        let time = 500 + Double(at) / 16_000
        var mic = Array(echo[at..<at + part])
        // A 10 ms burst every 700 ms, even when the echo already sounds like speech.
        if at % (7 * part) == 0 {
            for i in 0..<160 { mic[i] += 0.15 * sin(Float(i) * 0.6) }
        }
        ear.playing(Array(played[at..<at + part]), at: time)
        if ear.hear(mic, at: time).isTalking { #expect(!ear.hasClearSpeech) }
    }
}

/// Once Aurafall pauses for clear speech, what it hears from then on tells who that is.
@Test func afterAPauseOnlyTheirVoiceIsLeft() throws {
    let second = 16_000, begins = 5 * second, paused = begins + second / 2, end = 8 * second, part = 1600
    let said = try spoken(reply, by: "Daniel").prefix(paused), played = said + [Float](repeating: 0, count: end - said.count), echo = throughTheRoom(Array(played))
    let voice = try spoken("The meeting should be at four, and please tell Sam about it", by: "Samantha").map { $0 * 0.6 }
    for talks in [false, true] {
        let ear = TalkOver()
        ear.begin()
        for at in stride(from: 0, to: end, by: part) {
            let time = 500 + Double(at) / 16_000
            ear.playing(Array(played[at..<at + part]), at: time)
            _ = ear.hear((at..<at + part).map { echo[$0] + (talks && voice.indices.contains($0 - begins) ? voice[$0 - begins] : 0) }, at: time)
        }
        let alone = ear.alone()
        #expect(abs(Double(alone.sound.count) / 16_000 - 2.1) < 0.25)   // the pause without the echo
        #expect(talks ? alone.voice > 1 : alone.voice < 0.1 && alone.quiet > 1.5, "\(alone.voice) s of voice, \(alone.quiet) s quiet")
        if talks { #expect(abs(loudness(alone.sound[...]) - loudness(voice[(end - begins - alone.sound.count)..<min(voice.count, end - begins)])) < 3) }
    }
}

@Test func aSilentRoomIsNobodyTalking() throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    for (loudness, isTalk) in [(Float(0.0005), false), (0.004, true)] {
        let tap = AudioTap(), buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600))
        buffer.frameLength = 1600
        for i in 0..<1600 { buffer.floatChannelData![0][i] = .random(in: -loudness...loudness) }
        tap.ingest(buffer)
        #expect(tap.isAudible == isTalk)
    }
}

@Test func soundIsKeptInTime() {
    var track = TalkOver.Track()
    track.add([1, 2, 3], at: 10)
    #expect(track.part(at: 10 + 1 / 16_000, count: 4) == [2, 3, 0, 0])
    track.add([4], at: track.end + 0.001)   // two clocks are never quite the same
    #expect(track.samples == [1, 2, 3, 4])
    track.add([5], at: track.end + 0.5)
    #expect(track.samples.count == 8005 && track.samples.last == 5)
    track.add([7], at: track.end - 0.015)   // the one before came late: nothing said so far is lost
    #expect(track.samples.count == 8006 && track.samples.suffix(2) == [5, 7])
    track.forget(before: track.end - 1 / 16_000)
    #expect(track.samples == [7])
    track.add([6], at: 99)
    #expect(track.samples == [6] && track.start == 99)
    track.add([8], at: 98)
    #expect(track.samples == [8] && track.start == 98)
}

@MainActor @Test func theReplyItselfIsNobodyTalking() {
    let reply = ["moved", "the", "meeting", "to", "three"], start = Date()
    /// Whether each look in turn, a third of a second apart, would stop the reply. `taking`: how long each takes.
    func looks(_ heard: [String], every gap: TimeInterval = 0.33, taking: TimeInterval = 0, isStop: Bool = false, isSure: Bool = true) -> [Bool] {
        var interruption = TalkOver.Interruption()
        return heard.enumerated().map { interruption.isReal($1.split(separator: " ").map(String.init), over: reply, isStop: isStop, isSure: isSure, begun: start + Double($0) * gap, at: start + Double($0) * gap + taking) }
    }
    #expect(looks(["", "the meeting", "moved to three", "the meeting"]) == [false, false, false, false])   // its own words
    #expect(looks(["okay", "excuse me", "that's it"]) == [false, false, false])   // what is left of its sound
    #expect(looks(["i'd like", "i'd like to know", "i'd like to know when"]) == [false, true, true])
    #expect(looks(["i'd like", "i'd like to know"], every: 3) == [false, false])
    #expect(looks(["i'd like", "i'd like to know"], every: 1.5, taking: 1.3) == [false, true])   // a slow Mac
    #expect(looks(["what", "what about the meeting"]) == [false, true])   // about the reply itself
    #expect(looks(["i'd like", "i'd like to know", "i'd like to know when"], isSure: false) == [false, false, false] && looks(["no wait open the calendar"], isSure: false) == [true])
    #expect(looks(["wait"]) == [true] && looks(["no"]) == [true] && looks(["stop talking"], isStop: true) == [true])
    #expect(looks(["等 一 下"]) == [true] && looks(["别 说 了"]) == [true] && looks(["好 的"]) == [false])
    #expect(looks(["the meeting to three no"]) == [false])   // mostly its own
    let brief = ["wait", "hold on", "等 一 下", "no no it's not", "thank you", ""].map { TalkOver.Interruption.isBrief($0.split(separator: " ").map(String.init)) }
    #expect(brief == [true, true, true, false, false, false])
    #expect(Voice.onlyAsksForQuiet("Hold on a second.") && Voice.onlyAsksForQuiet("Wait, wait.") && !Voice.onlyAsksForQuiet("No.") && !Voice.onlyAsksForQuiet("Wait, open Notes.") && !Voice.onlyAsksForQuiet(""))
}

/// Talking over a spoken reply, through the whole live pipeline, without Claude. The reply isn't really played: this is what the microphone would hear of it.
/// Opt-in: AURAFALL_E2E=1 swift test --filter e2eTalkingOverAReply
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eTalkingOverAReply() async throws {
    let locked = Voice.isScreenLocked
    Voice.isScreenLocked = { false }
    defer { Voice.isScreenLocked = locked }
    let session = Session.shared, voice = Voice.shared, settings = AppSettings.shared, path = settings.claudePath, silentClaude = try makeSilentClaude()
    (Agent.sharesScreen, settings.speakReplies, settings.claudePath) = (false, false, silentClaude.path)
    let mac = PretendMac()
    Tools.standIn = { await mac.run($0, $1) }
    await Dictation.shared.load()
    let player = voice.player
    var isPaused = false, pauses = 0
    voice.player = ({ (isPaused, pauses) = (true, pauses + 1); return true }, { isPaused = false })
    defer { voice.player = player; voice.stop(); Agent.shared.interrupt(); (Tools.standIn, settings.speakReplies, settings.claudePath, session.phase) = (nil, true, path, .idle); try? FileManager.default.removeItem(at: silentClaude) }
    let played = try spoken(reply, by: "Daniel"), echo = throughTheRoom(played), format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!, part = 1600
    let everyone = VoiceCheck.shared, samantha = try await ownersCheck()
    defer { (VoiceCheck.shared, settings.onlyMyVoice) = (everyone, false); for profile in samantha.profiles { try? samantha.forget(profile) } }
    let wait = "No wait, open the calendar and look at tomorrow", friday = "What about the meeting on Friday?"
    // `alarm`: so many seconds before they begin, it pauses for nothing.
    let every: [(words: String, speaker: String, key: String, isOnlyHer: Bool, alarm: Double?)] = [
        ("", "", "", false, nil), (wait, "Samantha", "calendar", false, nil), (friday, "Rishi", "friday", false, nil), ("Actually, tell Claude Code to run the tests again", "Karen", "tests", false, nil),
        (wait, "Samantha", "calendar", true, nil), (friday, "Samantha", "friday", true, nil), (friday, "Rocko (English (US))", "", true, nil),
        ("The meeting should be at four", "Samantha", "four", true, nil), ("Can you also send it to my sister", "Karen", "sister", false, nil),
        ("The meeting should be at four", "Samantha", "four", true, 0.8), ("The meeting should be at four", "Samantha", "four", true, 0.3),
        ("Make it five", "Samantha", "make it", true, nil), ("Make it five", "Karen", "make it", false, nil), ("Make it five", "Rocko (English (US))", "", true, nil)]
    for (words, speaker, key, isOnlyHer, alarm) in every {
        (VoiceCheck.shared, settings.onlyMyVoice) = (isOnlyHer ? samantha : everyone, isOnlyHer)
        Agent.shared.interrupt()
        session.phase = .idle
        #expect(await voice.prepare())
        session.micOn = true
        voice.setMuted(true, saying: reply)
        let sent = session.transcript.count, talk = words.isEmpty ? [] : try spoken(words, by: speaker).map { $0 * 0.6 }, begins = 48_000, clock = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        var stopped: Int?, silentAt: Int?, next = 0   // `next`: how much of the reply was played
        (isPaused, pauses) = (false, 0)
        for at in stride(from: 0, to: played.count + 112_000, by: part) {
            try await Task.sleep(for: .seconds(max(0.001, Double(at + part) / 16_000 - (AVAudioTime.seconds(forHostTime: mach_absolute_time()) - clock))))   // a part comes when it is over
            if let alarm, at == begins - Int(alarm * 10) * part { voice.tap.onTalkOver?() }
            if stopped == nil, !voice.canBeTalkedOver { stopped = at }
            if silentAt == nil, at > begins, isPaused || stopped != nil { silentAt = at }
            let isPlaying = next + part <= played.count && stopped == nil && !isPaused, buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(part)))
            if stopped == nil { voice.tap.talkOver.playing(isPlaying ? Array(played[next..<next + part]) : [Float](repeating: 0, count: part), at: clock + Double(at) / 16_000) }
            if next + part > played.count, stopped == nil, !isPaused { voice.setMuted(false); stopped = at }
            buffer.frameLength = AVAudioFrameCount(part)
            for i in 0..<part {
                buffer.floatChannelData![0][i] = (isPlaying ? echo[next + i] : .random(in: -0.0005...0.0005)) + (talk.indices.contains(at + i - begins) ? talk[at + i - begins] : 0)
            }
            if isPlaying { next += part }
            voice.tap.ingest(buffer, at: clock + Double(at) / 16_000)
        }
        let requests = session.transcript.dropFirst(sent).filter { $0.hasPrefix("You:") }
        print("TALKOVER\t\(isOnlyHer ? "only Samantha counts, " : "")\(speaker): \(words)\(alarm == nil ? "" : " (after a false alarm)")\tsilent after \(String(format: "%.1f", Double((silentAt ?? 0) - begins) / 16_000)) s, stopped after \(String(format: "%.1f", Double((stopped ?? 0) - begins) / 16_000)) s, \(pauses) pauses\t→\t\(Array(requests))")
        // It is silent at once, whoever it is. Then it goes on to the end, or it is their turn.
        if words.isEmpty { #expect(pauses == 0) }
        if key.isEmpty {
            #expect(requests.isEmpty && next + part > played.count)
        } else {
            // The recognizer writes the time as either “four” or “4”.
            let matches = requests.allSatisfy { request in
                request.lowercased().contains(key) || key == "four" && Voice.words(request).suffix(2) == ["at", "4"]
            }
            #expect(requests.count == 1 && matches)
            #expect((stopped ?? .max) >= begins && (silentAt ?? .max) - begins < 16_000 && next + part <= played.count)
        }
    }
}
