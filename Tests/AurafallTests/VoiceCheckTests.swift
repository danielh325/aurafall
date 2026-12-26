import AVFoundation
import FluidAudio
import Foundation
import Testing
@testable import Aurafall

private func tone(_ seconds: Double, _ level: Float) -> [Float] { (0..<Int(seconds * 16_000)).map { sin(Float($0) * 0.1) * level } }
private func emptyFolder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("aurafall-voice-\(UUID().uuidString)") }

@Test func judgesOnlyTheMomentsWithAVoice() async {
    let quiet = tone(4, 0.001)
    let speech = await VoiceCheck.speech(in: quiet + tone(1, 0.2) + quiet + tone(1, 0.2) + quiet)
    #expect(abs(Double(speech.count) / 16_000 - 2.4) < 0.1)   // both, with 0.1 s either side
    #expect(await VoiceCheck.speech(in: quiet).isEmpty)
    #expect(await VoiceCheck.speech(in: []).isEmpty)
    #expect(await VoiceCheck.speech(in: tone(30, 0.2)).count == 160_000)
}

@Test func shortSpeechNeedsAClearerMismatch() {
    let needed = [0.3, 0.5, 0.75, 1, 1.5, 2, 3, 4, 9].map(VoiceCheck.needed)
    #expect(needed == needed.sorted())
    #expect(needed.first == -0.04 && needed.last == 0.24 && abs(VoiceCheck.needed(for: 1.5) - 0.15) < 0.001)
}

@MainActor @Test func voiceIsKeptPrivatelyAndDeleted() throws {
    let folder = emptyFolder(), check = VoiceCheck(folder: folder), file = folder.appendingPathComponent("My voice/profiles.json"), files = FileManager.default
    defer { try? files.removeItem(at: folder) }
    let mac = VoiceCheck.Profile(microphone: "Mac", numbers: [Float](repeating: 0.1, count: 192)), headset = VoiceCheck.Profile(microphone: "Headset", numbers: [Float](repeating: 0.2, count: 192))
    try check.save([mac, headset])
    #expect(VoiceCheck(folder: folder).profiles == [mac, headset])
    #expect(try files.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    #expect(try files.attributesOfItem(atPath: file.deletingLastPathComponent().path)[.posixPermissions] as? Int == 0o700)
    try check.forget(mac)
    #expect(VoiceCheck(folder: folder).profiles == [headset])
    try check.forget(headset)
    #expect(!files.fileExists(atPath: file.deletingLastPathComponent().path))
    #expect(check.profiles.isEmpty)
    // A damaged file must not count as a voice.
    try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(#"[{"microphone":"Mac","numbers":[1,2]}]"#.utf8).write(to: file)
    #expect(VoiceCheck(folder: folder).profiles.isEmpty)
    try Data("nonsense".utf8).write(to: file)
    #expect(VoiceCheck(folder: folder).profiles.isEmpty)
}

@MainActor @Test func aSureSentenceHelpsWithTheNextShortOne() throws {
    /// A voice this much like the owner's; `side` is what else is in it.
    func voice(_ likeness: Float, side: Int) -> [Float] { (0..<192).map { $0 == 0 ? likeness : $0 == side ? sqrt(1 - likeness * likeness) : 0 } }
    let folder = emptyFolder(), check = VoiceCheck(folder: folder)
    defer { try? FileManager.default.removeItem(at: folder) }
    try check.save([.init(microphone: "Mac", numbers: voice(1, side: 1))])
    #expect(check.verdict(on: voice(0.15, side: 1), lasting: 1) == .tooShort)      // in doubt
    #expect(check.verdict(on: voice(0.15, side: 1), lasting: 3) == .someoneElse)
    #expect(check.verdict(on: voice(0.25, side: 1), lasting: 3) == .owner)
    #expect(check.recent == nil)                                                   // not sure enough to compare others with
    #expect(check.verdict(on: voice(0.6, side: 1), lasting: 3) == .owner)
    #expect(check.verdict(on: voice(0.15, side: 1), lasting: 1) == .owner)         // sounds like what the owner just said
    #expect(check.verdict(on: voice(0.15, side: 2), lasting: 1) == .someoneElse)   // doesn't
    #expect(check.verdict(on: voice(0.3, side: 3), lasting: 3) == .owner)
    // Through a second microphone that changes the owner's own voice this much, strangers sound more alike too.
    try check.save([.init(microphone: "Mac", numbers: voice(0, side: 1)), .init(microphone: "Headset", numbers: voice(1, side: 1))])
    #expect(check.verdict(on: voice(0.3, side: 3), lasting: 3) == .someoneElse)
    #expect(check.verdict(on: voice(0.8, side: 3), lasting: 3) == .owner)
    try check.save([.init(microphone: "Mac", numbers: voice(1, side: 1))])
    check.recent = (voice(0.6, side: 1), Date().addingTimeInterval(-120))
    #expect(check.verdict(on: voice(0.15, side: 2), lasting: 1) == .tooShort)
}

extension SharedAgentTests {
    /// People talking in the room mustn't wipe the answer the owner is reading.
    @MainActor @Test func turningSomeoneAwayKeepsTheAnswer() {
        let session = Session.shared, check = VoiceCheck(folder: emptyFolder()), answer = "It's 12 degrees."
        defer { session.reply = nil }
        session.reply = answer
        check.turnedAway()
        #expect(session.reply == answer)   // once, and nothing like the owner: just noise
        for _ in 0..<2 {
            check.turnedAway()
            #expect(session.reply == VoiceCheck.unsure + "\n\n" + answer)
        }
    }
}

@MainActor @Test func aSentenceEndsWithAPause() async throws {
    let tap = AudioTap(), format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    let feeding = Task {
        for (seconds, level) in [(0.5, Float(0.001)), (0.3, 0.2), (1, 0.001), (2, 0.2), (2, 0.001)] {   // a knock, then a sentence
            for _ in 0..<Int(seconds * 20) {
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 800)!
                buffer.frameLength = 800
                for i in 0..<800 { buffer.floatChannelData![0][i] = sin(Float(i) * 0.1) * level }
                tap.ingest(buffer)
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }
    defer { feeding.cancel() }
    let said = try await VoiceCheck.nextSentence(from: tap)
    #expect(await VoiceCheck.speech(in: said).count >= 32_000)
    await #expect(throws: ToolError.self) { try await VoiceCheck.nextSentence(from: AudioTap(), giveUpAfter: 0.3) }
}

// MARK: With the real model

/// The model once downloaded to $AURAFALL_VOICE_MODEL/Speech, and a folder of its own for the profile.
@MainActor private func realCheck() async throws -> VoiceCheck {
    let model = try #require(ProcessInfo.processInfo.environment["AURAFALL_VOICE_MODEL"]), folder = emptyFolder()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("Speech"), withDestinationURL: URL(fileURLWithPath: model).appendingPathComponent("Speech"))
    let check = VoiceCheck(folder: folder)
    try #require(await check.load())
    return check
}
private let sentences = ["The morning train was late again, so we walked along the river.", "Please bring three warm jackets and a bottle of water.",
                         "My neighbor's dog always barks when the mail arrives.", "She found an old photo of the harbor in a blue box.",
                         "Could you tell me which bus goes to the museum?", "Fresh bread, green apples and a little cheese would be perfect."]

/// How often is the owner turned away, and how often does a stranger get through? Real people reading aloud; none of the owners were used to choose the limits.
/// AURAFALL_SPEECH: folders of LibriSpeech speakers (openslr.org/12, CC BY 4.0), first the owners', then more strangers'.
/// Opt-in: AURAFALL_E2E=1 AURAFALL_VOICE_MODEL=… AURAFALL_SPEECH=…/test-clean,…/dev-clean swift test --filter e2eTellsRealPeopleApart
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_SPEECH"] != nil))
func e2eTellsRealPeopleApart() async throws {
    struct Person { let id: String, isWoman: Bool, isOwner: Bool; var learned: [[Float]] = [], said: [String: [[Float]]] = [:], next: [[Float]] = [] }
    let folders = ProcessInfo.processInfo.environment["AURAFALL_SPEECH"]!.split(separator: ",").map { URL(fileURLWithPath: String($0)) }
    let list = try String(contentsOf: folders[0].deletingLastPathComponent().appendingPathComponent("SPEAKERS.TXT"), encoding: .utf8).split(separator: "\n").map { $0.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) } }
    func inside(_ url: URL) throws -> [URL] { try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil).sorted { $0.path < $1.path } }
    func samples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url), buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }
    let check = try await realCheck(), model = try #require(check.model)
    let lengths = [1.0, 2, 4, 8], rooms: [Room] = [.clean, .fan, .people, .echo, .headset], others = try spoken("so I said we should meet on Tuesday and she wanted to bring the whole team along for lunch because the office was closed", by: "Moira")
    func key(_ room: Room, _ seconds: Double) -> String { "\(room.rawValue) \(Int(seconds))" }
    var people: [Person] = []
    for (n, folder) in folders.enumerated() {
        for person in try inside(folder) {
            let id = person.lastPathComponent, chapters = try inside(person)
            var new = Person(id: id, isWoman: list.first { $0[0] == id }?[1] == "F", isOwner: n == 0)
            var readings: [[Float]] = [], first: [[Float]] = []
            reading: for (c, chapter) in chapters.enumerated() {
                for url in try inside(chapter) where url.pathExtension == "flac" {
                    if readings.count == (n == 0 ? 14 : 2) { break reading }
                    let voice = await VoiceCheck.speech(in: try samples(url))   // at most 10 s
                    if n == 0, c == 0, first.count < 6, voice.count > 48_000 { first.append(Array(voice.prefix(48_000))) }
                    else if voice.count >= 128_000, n > 0 || c > 0 || chapters.count == 1 { readings.append(voice) }   // from another chapter where there is one
                }
            }
            new.learned = first
            for reading in readings {
                for room in rooms {
                    let there = room.apply(reading, others: others)
                    for seconds in lengths { new.said[key(room, seconds), default: []].append(try await VoiceCheck.numbers(of: Array(there.prefix(Int(seconds * 16_000))), model)) }
                }
                if reading.count >= 96_000 { new.next.append(try await VoiceCheck.numbers(of: Array(reading[80_000..<96_000]), model)) }
            }
            people.append(new)
        }
    }
    let owners = people.filter { $0.isOwner && $0.learned.count == 6 }
    print("PEOPLE \(owners.count) owners, \(people.count - 1) strangers for each")
    func share(_ hits: [Bool]) -> String { String(format: "%5.1f%% of %d", 100 * Double(hits.filter { $0 }.count) / Double(max(1, hits.count)), hits.count) }
    var refused: [Bool] = []
    for (room, learnedIn) in rooms.map({ ($0, [Room.clean]) }) + [(.headset, [.clean, .headset])] {
        for seconds in lengths {
            var own: [Bool] = [], same: [Bool] = [], different: [Bool] = [], closest: [Bool] = []
            for owner in owners {
                for mic in Room.allCases where learnedIn.contains(mic) { try await check.learn(owner.learned.map { mic.apply($0, others: others) }, microphone: mic.rawValue) }
                func passes(_ person: Person) -> [Bool] { (person.said[key(room, seconds)] ?? []).prefix(person.id == owner.id ? 14 : 2).map { check.recent = nil; return check.verdict(on: $0, lasting: seconds) != .someoneElse } }
                own += passes(owner)
                let strangers = people.filter { $0.id != owner.id }.map { ($0.isWoman == owner.isWoman, passes($0)) }
                same += strangers.filter(\.0).flatMap(\.1); different += strangers.filter { !$0.0 }.flatMap(\.1)
                closest += strangers.map(\.1).max { $0.filter { $0 }.count < $1.filter { $0 }.count } ?? []
                for profile in check.profiles { try check.forget(profile) }
            }
            if seconds >= 2, learnedIn.contains(room) || room != .headset { refused += own.map { !$0 } }
            print("VOICES\t\(room.rawValue)\tlearned \(learnedIn.map(\.rawValue).joined(separator: "+"))\t\(Int(seconds)) s\towner refused \(share(own.map { !$0 }))\tstrangers through: same sex \(share(same)), other sex \(share(different)), most similar voice \(share(closest))")
        }
    }
    // A one-second command shortly after a sentence that was surely the owner's.
    var own: [Bool] = [], same: [Bool] = []
    for owner in owners {
        try await check.learn(owner.learned, microphone: "Mac")
        for sentence in owner.said[key(.clean, 2)] ?? [] {
            check.recent = nil
            guard check.verdict(on: sentence, lasting: 2) == .owner, let recent = check.recent else { continue }
            func passes(_ numbers: [Float]) -> Bool { check.recent = recent; return check.verdict(on: numbers, lasting: 1) != .someoneElse }
            own += owner.next.map(passes); same += people.filter { $0.id != owner.id && $0.isWoman == owner.isWoman }.flatMap { $0.next.prefix(2) }.map(passes)
        }
        for profile in check.profiles { try check.forget(profile) }
    }
    print("VOICES\t1 s soon after the owner: owner refused \(share(own.map { !$0 })), same-sex strangers through \(share(same))")
    #expect(Double(refused.filter { $0 }.count) / Double(refused.count) < 0.05)
}

/// The live pipeline, from waking to "stop", with somebody else in the room. Without Claude. Opt-in: AURAFALL_E2E=1 AURAFALL_VOICE_MODEL=… swift test --filter e2eOnlyTheOwnerIsObeyed
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_VOICE_MODEL"] != nil && ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eOnlyTheOwnerIsObeyed() async throws {
    let session = Session.shared, voice = Voice.shared, settings = AppSettings.shared, path = settings.claudePath, silentClaude = try makeSilentClaude(), check = try await realCheck(), before = VoiceCheck.shared
    (Agent.sharesScreen, settings.speakReplies, settings.claudePath, settings.wakeByName, session.phase) = (false, false, silentClaude.path, true, .idle)
    let mac = PretendMac()
    Tools.standIn = { await mac.run($0, $1) }
    await Parakeet.shared.load()
    Voice.isScreenLocked = { false }
    #expect(await voice.prepare())   // as the app does at launch
    voice.stop()
    voice.waitForName()
    VoiceCheck.shared = check
    defer {
        VoiceCheck.shared = before
        (settings.onlyMyVoice, settings.wakeByName) = (false, false)
        voice.updateStandby(); voice.stop(); Agent.shared.interrupt()
        (Tools.standIn, settings.speakReplies, settings.claudePath, session.phase, session.reply) = (nil, true, path, .idle, nil)
        try? FileManager.default.removeItem(at: silentClaude)
    }
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512
    /// Plays it with room noise in real time; returns when `isDone` first held, in seconds after the voice ended.
    func say(_ words: String, by speaker: String, until isDone: () -> Bool) async throws -> Double? {
        let (samples, voiceEnd) = try audio([(words, silence: 1.6)], by: speaker), began = Date()
        var at: Double?
        for n in 0..<samples.count / frames {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames { buffer.floatChannelData![0][i] = samples[n * frames + i] + Float.random(in: -0.002...0.002) }
            voice.tap.ingest(buffer)
            if at == nil, isDone() { at = Date().timeIntervalSince(began) - voiceEnd }
            try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 24_000 - Date().timeIntervalSince(began))))
        }
        return at
    }
    func shown(_ time: Double?) -> String { time.map { String(format: "%+.2f", $0) } ?? "never" }
    func requests() -> Int { session.transcript.filter { $0.hasPrefix("You:") }.count }
    // Most of the Mac's voices sound too much like each other; this one is clearly somebody else.
    let owner = "Samantha", other = "Grandpa (English (US))", long = "make the text on this page bigger"
    try await check.learn(sentences.map { try spoken($0, by: owner) }, microphone: "Mac")
    for isOn in [false, true] {
        settings.onlyMyVoice = isOn
        var did = ["owner: hi": try await say("Hi Jarvis", by: owner) { session.micOn }]
        for (name, speaker) in [("owner", owner), ("other", other)] {
            for words in [long, "open Cursor and scroll down", "scroll down"] {
                let (log, sent) = (mac.log.count, requests())
                did["\(name): \(words)"] = try await say(words, by: speaker) { mac.log.count > log || requests() > sent }
                if !session.isFree { Agent.shared.interrupt(); session.phase = .idle }
            }
        }
        #expect((session.reply?.hasPrefix(VoiceCheck.unsure) == true) == isOn)
        session.phase = .thinking
        did["other: stop"] = try await say("stop", by: other) { session.phase == .idle }
        did["other: hi"] = try await say("Hi Jarvis", by: other) { session.micOn }
        if session.micOn { voice.stop() }
        print("OWNER only my voice \(isOn):", did.sorted { $0.key < $1.key }.map { "\($0.key) \(shown($0.value))" }.joined(separator: ", "))
        for (what, at) in did { #expect((at == nil) == (isOn && what.hasPrefix("other") && what != "other: stop"), "\(what)") }
    }
}

/// What checking the voice adds to the time a request takes. Opt-in: AURAFALL_E2E=1 AURAFALL_VOICE_MODEL=… swift test --filter e2eCheckingTakesNoTime
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_VOICE_MODEL"] != nil && ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eCheckingTakesNoTime() async throws {
    let check = try await realCheck(), clock = ContinuousClock()
    #expect(await Parakeet.shared.load())
    try await check.learn(sentences.map { try spoken($0, by: "Samantha") }, microphone: "Mac")
    for count in [1, 2, 4] {
        let said = try sentences.prefix(count).flatMap { try spoken($0, by: "Samantha") }
        var alone: [Duration] = [], both: [Duration] = [], checking: [Duration] = []
        for _ in 0..<15 {
            alone.append(await clock.measure { _ = await Parakeet.shared.transcribe(said) })
            checking.append(await clock.measure { _ = await check.judge(said) })
            both.append(await clock.measure { async let who = check.judge(said); _ = await Parakeet.shared.transcribe(said); _ = await who })
        }
        print("SPEED \(String(format: "%.1f", Double(said.count) / 16_000)) s of speech: words \(alone.sorted()[7]), voice \(checking.sorted()[7]), both at once \(both.sorted()[7])")
    }
}
