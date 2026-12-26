import AVFoundation
import Foundation
import Testing
@testable import Aurafall

private func tone(_ seconds: Double, _ level: Float) -> [Float] { (0..<Int(seconds * 16_000)).map { sin(Float($0) * 0.1) * level } }
private func emptyFolder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("aurafall-voice-\(UUID().uuidString)") }
private func seconds(_ stretches: [Range<Int>]) -> [Double] { stretches.map { Double($0.count) / 16_000 } }

@Test func findsWhereSomebodySpeaks() {
    let quiet = tone(4, 0.001), stretches = VoiceCheck.stretches(in: quiet + tone(1, 0.2) + quiet + tone(1, 0.2) + tone(0.1, 0.001) + tone(1, 0.2) + quiet)
    #expect(stretches.count == 2 && zip(seconds(stretches), [1.2, 2.3]).allSatisfy { abs($0 - $1) < 0.05 })   // with 0.1 s either side; so short a pause isn't one
    #expect(VoiceCheck.stretches(in: quiet).isEmpty)
    #expect(VoiceCheck.stretches(in: []).isEmpty)
}

@Test func theMoreIsSaidTheMoreItHasToSoundLikeTheOwner() {
    let needed = [0.3, 0.5, 0.75, 1, 1.5, 2, 3, 4, 9].map(VoiceCheck.needed)
    #expect(needed == needed.sorted())
    #expect(needed.first == 0.20 && needed.last == 0.37 && abs(VoiceCheck.needed(for: 1.5) - 0.29) < 0.001)
}

@MainActor @Test func voiceIsKeptPrivatelyAndDeleted() throws {
    let folder = emptyFolder(), check = VoiceCheck(folder: folder), file = folder.appendingPathComponent("My voice/profiles.json"), files = FileManager.default
    defer { try? files.removeItem(at: folder) }
    let mac = VoiceCheck.Profile(microphone: "Mac", voice: [Float](repeating: 0.1, count: 192)), headset = VoiceCheck.Profile(microphone: "Headset", voice: [Float](repeating: 0.2, count: 192))
    try check.save([mac, headset])
    #expect(VoiceCheck(folder: folder).profiles == [mac, headset])
    #expect(try files.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    #expect(try files.attributesOfItem(atPath: file.deletingLastPathComponent().path)[.posixPermissions] as? Int == 0o700)
    try check.forget(mac)
    #expect(VoiceCheck(folder: folder).profiles == [headset])
    try check.forget(headset)
    #expect(!files.fileExists(atPath: file.deletingLastPathComponent().path))
    #expect(check.profiles.isEmpty)
    // Neither a damaged file nor a voice from an earlier model, which means nothing to this one, counts as the owner's.
    try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    for saved in [#"[{"microphone":"Mac","voice":[1,2]}]"#, "nonsense", #"[{"microphone":"Mac","numbers":\#([Float](repeating: 0.1, count: 192))}]"#] {
        try Data(saved.utf8).write(to: file)
        #expect(VoiceCheck(folder: folder).profiles.isEmpty)
    }
}

@MainActor @Test func inDoubtNothingIsDone() throws {
    /// A voice this much like the owner's; `side` is what else is in it.
    func voice(_ likeness: Float, side: Int = 1) -> [Float] { (0..<192).map { $0 == 0 ? likeness : $0 == side ? sqrt(1 - likeness * likeness) : 0 } }
    let folder = emptyFolder(), check = VoiceCheck(folder: folder)
    defer { try? FileManager.default.removeItem(at: folder) }
    try check.save([.init(microphone: "Mac", voice: voice(1))])
    #expect(check.verdict(on: voice(0.4), lasting: 3) == .owner)
    #expect(check.verdict(on: voice(0.3), lasting: 3) == .unsure)
    #expect(check.verdict(on: voice(0.3), lasting: 1) == .owner)
    #expect(check.verdict(on: voice(0.2), lasting: 3) == .someoneElse)
    #expect(VoiceCheck.Verdict.owner.isObeyed && VoiceCheck.Verdict.off.isObeyed && !VoiceCheck.Verdict.unsure.isObeyed && !VoiceCheck.Verdict.someoneElse.isObeyed)
    try check.save(check.profiles + [.init(microphone: "Headset", voice: voice(0.2, side: 2))])   // sounding like either is enough
    #expect(check.verdict(on: voice(0.2, side: 2), lasting: 3) == .owner)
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
    #expect(seconds(VoiceCheck.stretches(in: said)).reduce(0, +) >= 2)
    await #expect(throws: ToolError.self) { try await VoiceCheck.nextSentence(from: AudioTap(), giveUpAfter: 0.3) }
}

// MARK: With the real model

/// The Mac's voices are made by a few engines and those of one engine sound related, which people don't. These don't.
private let owner = "Samantha", others = ["Grandpa (English (US))", "Fred", "Junior"]

/// One that has learned the owner's voice.
@MainActor private func ownersCheck() async throws -> VoiceCheck {
    await record(VoiceCheckSettings.sentences.map { (owner, 175, $0) })
    let check = VoiceCheck(folder: emptyFolder())
    try await check.learn(VoiceCheckSettings.sentences.map { try spoken($0, by: owner) }, microphone: "Mac")
    return check
}

@MainActor @Test func tellsTheOwnerFromOthers() async throws {
    let check = try await ownersCheck(), words = "make the text on this page bigger"
    defer { for profile in check.profiles { try? check.forget(profile) } }
    await record(([owner] + others).map { ($0, 175, words) } + [(owner, 175, "scroll down"), (others[0], 175, VoiceCheckSettings.sentences[2])])
    #expect(await check.judge(try spoken(words, by: owner)) == .owner)
    #expect(await check.judge(try spoken("scroll down", by: owner)) == .owner)
    for other in others { #expect(await check.judge(try spoken(words, by: other)) == .someoneElse, "\(other)") }
    #expect(await check.judge(tone(2, 0.0001)) == .unsure)   // nobody
    // The voice doesn't depend on how loud it is, nor on how much silence is around it.
    #expect(await check.judge(tone(2, 0) + (try spoken(words, by: owner)).map { $0 * 0.2 } + tone(2, 0)) == .owner)
    // Somebody else may not say one of the sentences.
    let sentences = try VoiceCheckSettings.sentences.enumerated().map { try spoken($1, by: $0 == 2 ? others[0] : owner) }
    await #expect(throws: ToolError.self) { try await check.learn(sentences, microphone: "Mac") }
}

extension SharedAgentTests {
    /// People talking in the room mustn't wipe the answer the owner is reading.
    @MainActor @Test func turningSomeoneAwayKeepsTheAnswer() {
        let session = Session.shared, check = VoiceCheck(folder: emptyFolder()), answer = "It's 12 degrees."
        defer { session.reply = nil }
        session.reply = answer
        for who in [VoiceCheck.Verdict.someoneElse, .someoneElse, .unsure, .someoneElse] { check.turnedAway(who) }   // others can talk as much as they like
        #expect(session.reply == answer)
        check.turnedAway(.unsure)
        #expect(session.reply == answer && session.notice != nil)
        for _ in 0..<2 {   // it may have been the owner, who tries again
            check.turnedAway(.unsure)
            #expect(session.reply == VoiceCheck.unsure + "\n\n" + answer)
        }
    }

    @MainActor @Test func whatOthersSayIsLeftOut() async throws {
        let before = VoiceCheck.shared, request = "open the calendar for next week", remark = "did you see the game last night, it was really good"
        VoiceCheck.shared = try await ownersCheck()
        AppSettings.shared.onlyMyVoice = true
        defer {
            for profile in VoiceCheck.shared.profiles { try? VoiceCheck.shared.forget(profile) }
            (VoiceCheck.shared, AppSettings.shared.onlyMyVoice) = (before, false)
        }
        let short = ["no way", "tell me more", "what time is it"]
        await record([(owner, 175, request), (others[0], 175, remark)] + short.map { (others[1], 175, $0) })
        let own = try spoken(request, by: owner), other = try spoken(remark, by: others[0]), pause = tone(0.4, 0)
        func pick(_ sound: [Float], _ ear: OwnWords = OwnWords()) async -> (heard: OwnWords.Heard, ear: OwnWords) { (await ear.pick(from: sound), ear) }
        var (heard, ear) = await pick(own)
        #expect(heard.who == .owner && !ear.isCut && heard.samples == own && ear.isOwner)
        (heard, ear) = await pick(own + pause + other, ear)
        #expect(heard.who == .owner && ear.isCut && heard.isOver)   // so there's no need to wait until the other is quiet
        #expect(Array(heard.samples.prefix(own.count)) == own && VoiceCheck.stretches(in: heard.samples).last!.upperBound < own.count + pause.count)
        (heard, ear) = await pick(other + pause + own)
        #expect(heard.who == .owner && ear.isCut && !heard.isOver && Array(heard.samples.suffix(own.count - 1600)) == own.suffix(own.count - 1600))
        (heard, _) = await pick(own.prefix(VoiceCheck.stretches(in: own).last!.upperBound - 1600) + other)   // without a pause between them
        #expect(heard.who == .owner && heard.isOver)
        (heard, _) = await pick(own + (try short.flatMap { pause + (try spoken($0, by: others[1])) }))   // none of these is enough by itself
        #expect(heard.who == .owner && heard.isOver && VoiceCheck.stretches(in: heard.samples).last!.upperBound < own.count + pause.count)
        let stranger = OwnWords()
        heard = await stranger.pick(from: other)
        #expect(heard.who == .someoneElse && !heard.isOver && !stranger.isOwner)
        AppSettings.shared.onlyMyVoice = false
        heard = await stranger.pick(from: other)
        #expect(heard.who == .off && heard.samples == other && stranger.isOwner)
    }
}

// MARK: Opt-in

/// Real people: how often is the owner refused or cut short, and how often does somebody else get through? A room is a folder with a folder of recordings for each person:
/// the first four are learned from, the last eight are the test. LibriSpeech (openslr.org/12, CC BY 4.0) fits as it is.
/// Opt-in: AURAFALL_SPEECH=<room>,<room>… swift test --filter e2eTellsRealPeopleApart
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_SPEECH"] != nil))
func e2eTellsRealPeopleApart() async throws {
    struct Person { let name: String, isWoman: Bool, learned: [[Float]], said: [[Float]] }
    func samples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url), buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }
    func speech(_ samples: [Float]) -> [Float] { VoiceCheck.stretches(in: samples).flatMap { samples[$0] } }
    /// As while listening: looked at every 0.6 s. `shown` is when the words appear, `end` when it noticed that somebody else goes on.
    func follow(_ samples: [Float]) async -> (heard: OwnWords.Heard, isCut: Bool, shown: Double?, end: Double?) {
        let ear = OwnWords()
        var heard = OwnWords.Heard(samples: []), shown: Double?, end: Double?
        for upTo in Array(stride(from: 9_600, to: samples.count, by: 9_600)) + [samples.count] {
            heard = await ear.pick(from: Array(samples.prefix(upTo)))
            if ear.isOwner, shown == nil { shown = Double(upTo) / 16_000 }
            if heard.isOver, end == nil { end = Double(upTo) / 16_000 }
        }
        return (heard, ear.isCut, shown, end)
    }
    func share(_ hits: [Bool]) -> String { String(format: "%.1f%% of %d", 100 * Double(hits.filter { $0 }.count) / Double(max(1, hits.count)), hits.count) }
    func percent(_ parts: [Double]) -> String { String(format: "%.1f%%", 100 * parts.reduce(0, +) / Double(max(1, parts.count))) }

    let before = VoiceCheck.shared, check = VoiceCheck(folder: emptyFolder()), lengths = [1.0, 2, 3], pauses = [0.1, 0.6]
    try #require(await check.load())
    let model = try #require(check.model)
    (VoiceCheck.shared, AppSettings.shared.onlyMyVoice) = (check, true)
    defer { (VoiceCheck.shared, AppSettings.shared.onlyMyVoice) = (before, false) }
    var refused: [Double: [Bool]] = [:], sameSex: [Double: [Bool]] = [:], otherSex: [Double: [Bool]] = [:], alone: [(isObeyed: Bool, isCut: Bool, shown: Double?)] = [], strangersAlone: [(isObeyed: Bool, isShown: Bool, isUnsure: Bool)] = []
    var obeyed: [Double: [Bool]] = [:], ended: [Double: [Double]] = [:], ownCut: [Double: [Double]] = [:], othersCut: [Double: [Double]] = [:]
    for room in ProcessInfo.processInfo.environment["AURAFALL_SPEECH"]!.split(separator: ",").map({ URL(fileURLWithPath: String($0)) }) {
        let list = (try? String(contentsOf: room.deletingLastPathComponent().appendingPathComponent("SPEAKERS.TXT"), encoding: .utf8))?.split(separator: "\n").map { $0.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) } }
        var people: [Person] = [], voices: [String: [Double: [[Float]]]] = [:]
        for folder in try FileManager.default.contentsOfDirectory(at: room, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).filter(\.hasDirectoryPath).sorted(by: { $0.path < $1.path }) {
            let name = folder.lastPathComponent, files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            let clips = files.filter { ["wav", "flac"].contains($0.pathExtension) }.sorted { $0.path < $1.path }
            var learned: [[Float]] = [], n = 0
            while learned.count < 4, n < clips.count {
                let voice = speech(try samples(clips[n]))
                if voice.count >= 48_000 { learned.append(Array(voice.prefix(48_000))) }
                n += 1
            }
            let person = Person(name: name, isWoman: list?.first { $0[0] == name }?[1] == "F" || list == nil && name.hasPrefix("F"), learned: learned, said: try clips.dropFirst(n).suffix(8).map(samples))
            people.append(person)
            for voice in person.said.map(speech) {
                for length in lengths where voice.count >= Int(length * 16_000) { voices[name, default: [:]][length, default: []].append(try await model.numbers(of: Array(voice.prefix(Int(length * 16_000))))) }
            }
        }
        for (n, owner) in people.enumerated() {
            for profile in check.profiles { try check.forget(profile) }
            do { try await check.learn(owner.learned, microphone: "Mac") } catch { print("VOICES \(owner.name) has to record again"); continue }
            for length in lengths {
                func passes(_ person: Person) -> [Bool] { (voices[person.name]?[length] ?? []).map { check.verdict(on: $0, lasting: length) == .owner } }
                refused[length, default: []] += passes(owner).map { !$0 }
                sameSex[length, default: []] += people.filter { $0.name != owner.name && $0.isWoman == owner.isWoman }.flatMap(passes)
                otherSex[length, default: []] += people.filter { $0.isWoman != owner.isWoman }.flatMap(passes)
            }
            for said in owner.said {
                let (heard, isCut, shown, _) = await follow(Array(said.prefix(96_000)))
                alone.append((heard.who == .owner, isCut, shown))
            }
            let strangers = (people + people).dropFirst(n + 1).prefix(people.count - 1).sorted { ($0.isWoman == owner.isWoman ? 0 : 1) < ($1.isWoman == owner.isWoman ? 0 : 1) }
            for stranger in strangers.prefix(3) {
                for said in stranger.said.prefix(4) {
                    let (heard, _, shown, _) = await follow(Array(said.prefix(96_000)))
                    strangersAlone.append((heard.who == .owner, shown != nil, heard.who == .unsure))
                }
            }
            // A request, and somebody else goes on after a pause or right away.
            for (k, stranger) in strangers.prefix(2).enumerated() {
                for pause in pauses {
                    let own = Array(owner.said[k].prefix(40_000)), next = own.count + Int(pause * 16_000), all = own + [Float](repeating: 0, count: next - own.count) + stranger.said[k].prefix(56_000)
                    let (heard, _, _, end) = await follow(all)
                    func cut(_ range: Range<Int>) -> Double {
                        let voiced = VoiceCheck.stretches(in: all).flatMap { Array($0.clamped(to: range)) }
                        return Double(voiced.filter { heard.samples[$0] == 0 && all[$0] != 0 }.count) / Double(max(1, voiced.count))
                    }
                    obeyed[pause, default: []].append(heard.who == .owner)
                    ended[pause, default: []].append(end.map { $0 - Double(next) / 16_000 } ?? .infinity)
                    ownCut[pause, default: []].append(cut(0..<own.count))
                    othersCut[pause, default: []].append(cut(next..<all.count))
                }
            }
        }
    }
    for profile in check.profiles { try check.forget(profile) }
    for length in lengths { print("VOICES \(Int(length)) s: owner refused \(share(refused[length]!)), others let in: same sex \(share(sameSex[length]!)), other sex \(share(otherSex[length]!))") }
    let shown = alone.map { $0.shown ?? .infinity }.sorted()
    print("REQUEST alone: obeyed \(share(alone.map(\.isObeyed))), something left out \(share(alone.map(\.isCut))), shown after \(shown[shown.count / 2]) s (one in ten after \(shown[shown.count * 9 / 10]) s)")
    print("REQUEST by somebody else: obeyed \(share(strangersAlone.map(\.isObeyed))), in doubt \(share(strangersAlone.map(\.isUnsure))), ever shown \(share(strangersAlone.map(\.isShown)))")
    for pause in pauses {
        let ends = ended[pause]!.sorted()
        print("REQUEST and somebody else \(pause) s later: obeyed \(share(obeyed[pause]!)), left out: owner's \(percent(ownCut[pause]!)), other's \(percent(othersCut[pause]!)), ended \(String(format: "%.1f", ends[ends.count / 2])) s after they began, too early \(share(ends.map { $0 < 0 }))")
    }
    #expect(Double(alone.filter { !$0.isObeyed }.count) / Double(alone.count) < 0.06)
    #expect(Double(sameSex[3]!.filter { $0 }.count) / Double(sameSex[3]!.count) < 0.05)
}

/// The live pipeline, from waking to "stop", with somebody else in the room. Without Claude. Opt-in: AURAFALL_E2E=1 swift test --filter e2eOnlyTheOwnerIsObeyed
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eOnlyTheOwnerIsObeyed() async throws {
    let session = Session.shared, voice = Voice.shared, settings = AppSettings.shared, path = settings.claudePath, silentClaude = try makeSilentClaude(), check = try await ownersCheck(), before = VoiceCheck.shared
    (Agent.sharesScreen, settings.speakReplies, settings.claudePath, settings.wakeByName, session.phase) = (false, false, silentClaude.path, true, .idle)
    let mac = PretendMac()
    Tools.standIn = { await mac.run($0, $1) }
    await Dictation.shared.load()
    Voice.isScreenLocked = { false }
    #expect(await voice.prepare())   // as the app does at launch
    voice.stop()
    voice.waitForName()
    VoiceCheck.shared = check
    defer {
        for profile in check.profiles { try? check.forget(profile) }
        VoiceCheck.shared = before
        (settings.onlyMyVoice, settings.wakeByName) = (false, false)
        voice.updateStandby(); voice.stop(); Agent.shared.interrupt()
        (Tools.standIn, settings.speakReplies, settings.claudePath, session.phase, session.reply) = (nil, true, path, .idle, nil)
        try? FileManager.default.removeItem(at: silentClaude)
    }
    let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, frames = 512
    /// Plays it with room noise in real time: when `isDone` first held, in seconds after the first voice ended, and whether any words were shown.
    func say(_ parts: [(words: String, voice: String, silence: Double)], until isDone: () -> Bool) async throws -> (at: Double?, isShown: Bool) {
        let clips = try parts.map { try audio([($0.words, silence: $0.silence)], by: $0.voice) }, samples = clips.flatMap(\.samples), began = Date()
        var at: Double?, isShown = false
        for n in 0..<samples.count / frames {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames { buffer.floatChannelData![0][i] = samples[n * frames + i] + Float.random(in: -0.002...0.002) }
            voice.tap.ingest(buffer)
            if at == nil, isDone() { at = Date().timeIntervalSince(began) - clips[0].voiceEnd }
            isShown = isShown || !session.input.isEmpty
            try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 24_000 - Date().timeIntervalSince(began))))
        }
        return (at, isShown)
    }
    func requests() -> [String] { session.transcript.filter { $0.hasPrefix("You:") } }
    let other = others[0], long = "make the text on this page bigger", remark = "did you see the game last night, it was really good"
    var did: [(what: String, at: Double?, isShown: Bool, isExpected: Bool)] = []
    func listen(_ what: String, _ parts: [(String, String, Double)], isExpected: Bool, until isDone: () -> Bool) async throws {
        let (at, isShown) = try await say(parts, until: isDone)
        did.append((what, at, isShown, isExpected))
    }
    func request(_ what: String, _ parts: [(String, String, Double)], isExpected: Bool) async throws {
        let (log, sent) = (mac.log.count, requests().count)
        try await listen(what, parts, isExpected: isExpected) { mac.log.count > log || requests().count > sent }
        if !session.isFree { Agent.shared.interrupt(); session.phase = .idle }
    }
    settings.onlyMyVoice = true
    try await listen("other: hi", [("Hi Jarvis", other, 1.6)], isExpected: false) { session.micOn }
    try await listen("other talks, owner: hi", [(remark, other, 0.5), ("Hi Jarvis", owner, 1.6)], isExpected: true) { session.micOn }
    for words in [long, "open Cursor and scroll down", "scroll down"] {
        try await request("owner: \(words)", [(words, owner, 1.6)], isExpected: true)
        try await request("other: \(words)", [(words, other, 1.6)], isExpected: false)
    }
    #expect(session.reply?.hasPrefix(VoiceCheck.unsure) != true)   // nobody was in doubt
    // What a friend says right after the request is neither part of it nor does it hold it up.
    try await request("owner, then other: \(long)", [(long, owner, 0.3), (remark + " and then we went home", other, 1.6)], isExpected: true)
    #expect(Voice.sameWords(requests().last ?? "", "You: \(long)"))
    session.phase = .thinking
    try await listen("other: stop", [("stop", other, 1.6)], isExpected: true) { session.phase == .idle }
    settings.onlyMyVoice = false
    try await listen("feature off, other: hi", [("Hi Jarvis", other, 1.6)], isExpected: true) { session.micOn }
    for (what, at, isShown, isExpected) in did {
        print("OWNER \(what): \(at.map { String(format: "%+.2f s", $0) } ?? "never")\(isShown ? ", shown" : "")")
        #expect((at != nil) == isExpected && (isExpected || !isShown), "\(what)")
    }
}

/// What the check adds to the time a request takes, and to the work of the processor. Opt-in: AURAFALL_E2E=1 swift test --filter e2eCheckingTakesNoTime
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
func e2eCheckingTakesNoTime() async throws {
    let before = VoiceCheck.shared, clock = ContinuousClock(), sentences = VoiceCheckSettings.sentences
    #expect(await Dictation.shared.load())
    VoiceCheck.shared = try await ownersCheck()
    AppSettings.shared.onlyMyVoice = true
    defer {
        for profile in VoiceCheck.shared.profiles { try? VoiceCheck.shared.forget(profile) }
        (VoiceCheck.shared, AppSettings.shared.onlyMyVoice) = (before, false)
    }
    /// Processor time of this process so far, in milliseconds.
    func work() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000 + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
    }
    for count in [1, 2, 4] {
        let said = try sentences.prefix(count).flatMap { try spoken($0, by: owner) }
        var words: [Duration] = [], both: [Duration] = [], followed: [Duration] = [], cost: [Double] = []
        for _ in 0..<15 {
            words.append(await clock.measure { _ = await Dictation.shared.transcribe(said) })
            both.append(await clock.measure { _ = await OwnWords().words(in: said) })
            let ear = OwnWords(), began = work()
            for upTo in Array(stride(from: 9_600, to: said.count, by: 9_600)) { _ = await ear.pick(from: Array(said.prefix(upTo))) }
            cost.append(work() - began)
            followed.append(await clock.measure { _ = await ear.words(in: said) })
        }
        print("SPEED \(String(format: "%.1f", Double(said.count) / 16_000)) s of speech: words alone \(words.sorted()[7]), with the voice \(both.sorted()[7]), after following it \(followed.sorted()[7]); following took the processor \(String(format: "%.0f", cost.sorted()[7])) ms")
    }
}
