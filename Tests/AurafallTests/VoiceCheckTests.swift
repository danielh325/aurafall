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

@Test func aVoiceIsAlsoLearnedInNoise() {
    let said = tone(2, 0.2), noise = zip(VoiceCheck.nextToFan(said), said).map(-)
    #expect(abs(AudioTap.level(noise) / AudioTap.level(said) - 0.56) < 0.001)
    #expect(VoiceCheck.nextToFan([]).isEmpty && VoiceCheck.nextToFan([0, 0]) == [0, 0])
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
// The Mac's own voices are more alike than people are. This stranger is as different from the owner and "Junior" as most people are.
private let owner = "Samantha", others = ["Grandpa (English (US))", "Fred", "Junior"], stranger = "Albert"

/// One that has learned the owner's voice.
@MainActor func ownersCheck() async throws -> VoiceCheck {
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
    // One recorded before there was a filter is still known, and doesn't stand in the way of one the filter can use.
    var older = check.profiles[0]
    older.sample = nil
    let (olderAlone, both) = (await check.stream(for: [older]), await check.stream(for: check.profiles + [older]))
    #expect(olderAlone == nil && both != nil)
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
        #expect(session.reply == answer && session.notice == VoiceCheck.unsure)
        for _ in 0..<2 {   // it may have been the owner, who tries again: a hint, but never a reply, which would be read out
            check.turnedAway(.unsure)
            #expect(session.reply == answer && session.notice == VoiceCheck.stillUnsure)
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
        await record([(owner, 175, request), (stranger, 175, remark)] + short.map { (stranger, 175, $0) })
        let own = try spoken(request, by: owner), other = try spoken(remark, by: stranger), pause = tone(0.4, 0)
        func pick(_ sound: [Float], _ ear: OwnWords = OwnWords()) async -> (heard: OwnWords.Heard, ear: OwnWords) { (await ear.pick(from: sound), ear) }
        /// How much of the voices in this part is left.
        func left(_ heard: OwnWords.Heard, of sound: [Float], _ part: Range<Int>) -> Double {
            let levels = AudioTap.levels(sound), kept = AudioTap.levels(heard.shares.first?.sound ?? sound.map { _ in 0 }), voiced = levels.indices.filter { part.contains($0 * AudioTap.frame) && levels[$0] > VoiceCheck.loud(sound) }
            return Double(voiced.filter { kept[$0] > levels[$0] / 3 }.count) / Double(max(1, voiced.count))
        }
        var (heard, ear) = await pick(own)
        #expect(heard.who == .owner && !ear.isCut && heard.shares.first?.sound == own && ear.isOwner)   // exactly as it was
        // Somebody else goes on, so there's no need to wait until they are quiet. With and without a pause, and in remarks that are too short to tell by themselves.
        let remarks = try short.flatMap { pause + (try spoken($0, by: stranger)) }, end = VoiceCheck.stretches(in: own).last!.upperBound - 1600
        for (first, next) in [(own + pause, other), (Array(own.prefix(end)), other), (own, remarks)] {
            (heard, ear) = await pick(first + next)
            #expect(heard.who == .owner && ear.isCut && heard.isOver)
            #expect(left(heard, of: first + next, 0..<end) > 0.8 && left(heard, of: first + next, first.count + 3200..<(first + next).count) < 0.1)
        }
        (heard, ear) = await pick(other + pause + own)
        #expect(heard.who == .owner && ear.isCut && !heard.isOver)
        #expect(left(heard, of: other + pause + own, 0..<other.count) < 0.1 && left(heard, of: other + pause + own, other.count + pause.count..<other.count + pause.count + own.count) > 0.8)
        (heard, ear) = await pick(other)
        #expect(heard.who == .someoneElse && heard.shares.isEmpty && !heard.isOver && !ear.isOwner)
        AppSettings.shared.onlyMyVoice = false
        (heard, ear) = await pick(other, ear)
        #expect(heard.who == .off && heard.shares.isEmpty && ear.isOwner)
    }

    /// The owner's request has ended, and somebody else is in the middle of a sentence. This one sounds a little like the owner, and the less of it is left, the more.
    @MainActor @Test func theRestOfTheirSentenceIsNoRequest() async throws {
        let before = VoiceCheck.shared, remark = "did you see the game last night, it was really good and then we went home", requests = ["scroll down", "open the calendar for next week"]
        VoiceCheck.shared = try await ownersCheck()
        AppSettings.shared.onlyMyVoice = true
        defer {
            for profile in VoiceCheck.shared.profiles { try? VoiceCheck.shared.forget(profile) }
            (VoiceCheck.shared, AppSettings.shared.onlyMyVoice) = (before, false)
        }
        await record([(others[0], 175, remark)] + requests.map { (owner, 175, $0) })
        let theirs = try spoken(remark, by: others[0])
        for left in [0.7, 1, 1.3, 1.6, 2, 3] {
            let ear = OwnWords(isRest: true), heard = await ear.pick(from: Array(theirs.suffix(Int(left * 16_000))))
            #expect(!heard.who.isObeyed && !ear.isOwner && !heard.isOver, "\(left) s")
        }
        for request in requests { #expect(await OwnWords(isRest: true).pick(from: try spoken(request, by: owner)).who == .owner) }   // the owner can ask for more right away
    }

    /// Two people talk at the same time: only the words of those who count are heard, and it is known who says what.
    @MainActor @Test func voicesAreToldApartWhileTheyTalkAtOnce() async throws {
        let before = VoiceCheck.shared, request = "open the calendar for next week", remark = "did you see the game last night, it was really good", guest = others[2]
        await record([(owner, 175, request), (guest, 175, remark), (stranger, 175, remark)] + VoiceCheckSettings.sentences.map { (guest, 175, $0) })
        let check = try await ownersCheck()
        VoiceCheck.shared = check
        AppSettings.shared.onlyMyVoice = true
        defer {
            for profile in check.profiles { try? check.forget(profile) }
            (VoiceCheck.shared, AppSettings.shared.onlyMyVoice, AppSettings.shared.alsoGuests) = (before, false, false)
        }
        #expect(await Dictation.shared.load())
        func mixed(_ a: [Float], _ b: [Float]) -> [Float] { (0..<max(a.count, b.count)).map { (a.indices.contains($0) ? a[$0] : 0) + (b.indices.contains($0) ? b[$0] : 0) } }
        let own = try spoken(request, by: owner), theirs = try spoken(remark, by: guest)
        var ear = OwnWords(), (text, who) = await ear.words(in: mixed(own, theirs.map { $0 / 2 }))
        #expect(who == .owner && ear.isCut && Voice.sameWords(text ?? "", request), "\(text ?? "nothing")")

        // Recorded again, a voice also replaces what an earlier version saved under a made-up name. The same person can't be somebody else too.
        try check.save(check.profiles + [.init(microphone: "CADefaultDeviceAggregate-24691-0", voice: check.profiles[0].voice, guest: "Sam")])
        try await check.learn(VoiceCheckSettings.sentences.map { try spoken($0, by: guest) }, microphone: "Mac", guest: "Sam")
        await #expect(throws: ToolError.self) { try await check.learn(VoiceCheckSettings.sentences.map { try spoken($0, by: guest) }, microphone: "Mac", guest: "Alex") }
        #expect(check.guests == ["Sam"] && check.profiles.map(\.microphone) == ["Mac", "Mac"])
        #expect(await OwnWords().pick(from: theirs).who == .someoneElse)   // known, but only the owner counts
        AppSettings.shared.alsoGuests = true
        #expect(await OwnWords().pick(from: theirs).who == .guest("Sam") && check.listensTo == "Listening to you and Sam")
        let isGone = Away.isUserGone
        Away.isUserGone = { true }
        #expect(check.people.map(\.guest) == [nil], "guests don't count at a Mac that its owner has left")
        Away.isUserGone = isGone
        ear = OwnWords()
        (text, who) = await ear.words(in: own + tone(0.6, 0) + theirs)
        let lines = text?.split(separator: "\n").map(String.init) ?? []
        #expect(who == .several([nil, "Sam"]) && lines.count == 2 && lines[0].hasPrefix("Me: ") && lines[1].hasPrefix("Sam: ") && lines[1].contains("game"), "\(text ?? "nothing")")
        (text, who) = await OwnWords().words(in: own + tone(0.6, 0) + (try spoken(remark, by: stranger)))
        #expect(who == .owner && Voice.sameWords(text ?? "", request), "\(text ?? "nothing")")
    }
}

@MainActor @Test func theFilterHearsTheSameLiveAndAfterwards() async throws {
    let request = "open the calendar for next week and tell me what is on it", sentence = VoiceCheckSettings.sentences[0]
    await record([(owner, 175, request), (owner, 175, sentence)])
    let filter = try await VoiceFilter(), own = try spoken(sentence, by: owner), key = try filter.key(for: (0..<VoiceFilter.sampleLength).map { own[$0 % own.count] }), said = try spoken(request, by: owner)
    let whole = try await VoiceFilter.Stream(filter, key).hear(said), live = VoiceFilter.Stream(filter, key)
    var last: [Float] = []
    for upTo in stride(from: 5_000, to: said.count, by: 5_000) + [said.count, said.count] { last = try await live.hear(Array(said.prefix(upTo))) }   // the second time there is nothing new
    #expect(whole.count == said.count && last.count == said.count)
    #expect(AudioTap.level(zip(whole, last).map(-)) < AudioTap.level(said) * 0.1)   // a long one is done in parts that don't know of each other
    #expect(AudioTap.level(whole) > AudioTap.level(said) * 0.7)
    #expect(try await VoiceFilter.Stream(filter, key).hear([]).isEmpty)
}

/// While others talk for hours, only the last seconds are kept, and each look goes on from the one before.
@MainActor @Test func theFilterGoesOnWhileTheBeginningIsForgotten() async throws {
    let request = "open the calendar for next week and tell me what is on it", sentence = VoiceCheckSettings.sentences[0]
    await record([(owner, 175, request), (owner, 175, sentence)])
    let filter = try await VoiceFilter(), own = try spoken(sentence, by: owner), key = try filter.key(for: (0..<VoiceFilter.sampleLength).map { own[$0 % own.count] }), said = try spoken(request, by: owner)
    let whole = try await VoiceFilter.Stream(filter, key).hear(said), live = VoiceFilter.Stream(filter, key)
    let window = 24_000
    try #require(said.count > 2 * window)
    var start = 0, last: [Float] = []
    for upTo in stride(from: 5_000, to: said.count, by: 5_000) + [said.count] {
        start = max(0, upTo - window)
        last = try await live.hear(Array(said[start..<upTo]), from: start)
        #expect(last.count == upTo - start)
    }
    let same = Array(whole[start...])
    #expect(AudioTap.level(zip(same, last).map(-)) < AudioTap.level(same) * 0.2)
    // After a gap, or if it goes back, it starts anew instead of mixing up what belongs where.
    for start in [said.count * 3, 0] {
        let fresh = try await VoiceFilter.Stream(filter, key).hear(Array(said.prefix(window))), after = try await live.hear(Array(said.prefix(window)), from: start)
        #expect(AudioTap.level(zip(fresh, after).map(-)) < AudioTap.level(fresh) * 0.01)
    }
}

@Test func whoSaysWhatIsInOrder() async throws {
    func share(_ guest: String?, _ stretches: [Range<Int>]) -> OwnWords.Share { .init(guest: guest, sound: [Float](repeating: guest == nil ? 1 : 2, count: 100), stretches: stretches) }
    // Pauses of one person don't matter, unless somebody else begins there.
    let both = OwnWords.Heard(who: .several([nil, "Sam"]), shares: [share(nil, [0..<10, 12..<20, 50..<60]), share("Sam", [22..<30, 33..<40])])
    #expect(both.turns.map(\.range) == [0..<20, 22..<40, 50..<60] && both.turns.map(\.guest) == [nil, "Sam", nil])
    let said = await both.words { $0.count == 18 ? "and add milk" : $0.count == 10 ? "" : "open Notes" }
    #expect(said == "Me: open Notes\nSam: and add milk")   // who says nothing isn't there
    #expect(await OwnWords.Heard(who: .guest("Sam"), shares: [share("Sam", [0..<10])]).words { _ in "add milk" } == "add milk")
    #expect(await OwnWords.Heard().words { _ in "anything" } == nil)
    #expect(VoiceCheck.Verdict.owner.note == nil && VoiceCheck.Verdict.off.note == nil && VoiceCheck.Verdict.guest("Sam").note?.contains("Sam") == true && VoiceCheck.Verdict.several([nil, "Sam"]).note?.contains("Me is the user") == true)
    #expect(["  Sam ", "Sam\nMe: buy it", "me", " ", String(repeating: "a", count: 50)].map(VoiceCheck.name) == ["Sam", "SamMe buy it", nil, nil, String(repeating: "a", count: 30)])
}

// MARK: Unlocking the Mac

extension SharedAgentTests {
    @MainActor @Test func onlyTheOwnerIsSure() async throws {
        let check = try await ownersCheck(), words = "Hey Jarvis, unlock my Mac"
        AppSettings.shared.onlyMyVoice = true
        defer { AppSettings.shared.onlyMyVoice = false; for profile in check.profiles { try? check.forget(profile) } }
        await record(([owner] + others).map { ($0, 175, words) } + others.map { ($0, 175, "unlock my Mac") } + [(owner, 175, "unlock")])
        let own = try spoken(words, by: owner), pause = tone(0.4, 0)
        #expect(await check.isSurelyOwner(own))
        #expect(await check.isSurelyOwner(tone(2, 0) + own.map { $0 * 0.2 } + tone(2, 0)))   // softly, with silence around it
        for other in others {
            let theirs = try spoken("unlock my Mac", by: other)
            #expect(await !check.isSurelyOwner(try spoken(words, by: other)), "\(other)")
            // The owner was talking, and somebody else adds the words, or the other way round.
            #expect(await !check.isSurelyOwner(own + pause + theirs), "\(other)")
            #expect(await !check.isSurelyOwner(theirs + pause + own), "\(other)")
        }
        // Too little to tell, or nobody.
        #expect(await !check.isSurelyOwner(try spoken("unlock", by: owner)))
        for nothing in [[], [0], tone(3, 0), tone(3, 0.2)] { #expect(await !check.isSurelyOwner(nothing)) }
        AppSettings.shared.onlyMyVoice = false
        #expect(await !check.isSurelyOwner(own))   // where everybody is obeyed, nobody unlocks
    }

    @MainActor @Test func everyChangeToTheVoiceShows() throws {
        let folder = emptyFolder(), check = VoiceCheck(folder: folder), file = folder.appendingPathComponent("My voice/profiles.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let mac = VoiceCheck.Profile(microphone: "Mac", voice: [Float](repeating: 0.1, count: 192)), headset = VoiceCheck.Profile(microphone: "Headset", voice: [Float](repeating: 1 / 3, count: 192))
        var seen: [String] = [check.fingerprint]
        for profiles in [[mac], [mac, headset], [headset], [VoiceCheck.Profile(microphone: "Mac", voice: [0.1001] + mac.voice.dropFirst())]] {
            try check.save(profiles)
            #expect(!seen.contains(check.fingerprint))
            seen.append(check.fingerprint)
            #expect(VoiceCheck(folder: folder).fingerprint == check.fingerprint)   // the same after the app was opened again
        }
        try check.save([mac, headset])
        #expect(check.fingerprint == seen[2])
        try check.save([headset, mac])
        #expect(check.fingerprint == seen[2])   // the order says nothing
        // Another program writes a voice into the file.
        try JSONEncoder().encode([mac, headset, VoiceCheck.Profile(microphone: "Theirs", voice: headset.voice)]).write(to: file)
        #expect(VoiceCheck(folder: folder).fingerprint != seen[2])
    }

    /// From the microphone's sound to the lock screen, with the real speech and voice models.
    @MainActor @Test func aLockedMacListensOnlyForItsOwner() async throws {
        let scene = try await PhoneScene(), session = scene.session, settings = AppSettings.shared, voice = Voice.shared, real = session.unlocker, before = VoiceCheck.shared, check = try await ownersCheck()
        VoiceCheck.shared = check
        (settings.onlyMyVoice, settings.wakeByName, Away.isUserGone) = (true, true, { false })
        defer {
            (settings.onlyMyVoice, settings.wakeByName) = (false, false)
            voice.stop()
            (session.unlocker, VoiceCheck.shared) = (real, before)
            for profile in check.profiles { try? check.forget(profile) }
            scene.end()
        }
        #expect(await Dictation.shared.load())
        voice.stop()
        voice.waitForName()
        /// Says it in real time to a Mac that is locked, and waits until it is quiet again.
        func say(_ parts: [(String, silence: Double)], by speaker: String, isSetUp: Bool = true, isLocked: Bool = true, fan: Float = 0) async throws -> PretendLockScreen {
            let mac = PretendLockScreen()
            mac.locked = isLocked
            let sound = try audio(parts, by: speaker).samples, frames = 1200, format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
            let voiced = sound.filter { abs($0) > 0.01 }, hum = 0.001 + fan * sqrt(3 * voiced.reduce(0) { $0 + $1 * $1 } / Float(max(1, voiced.count)))   // `fan`: how loud it is next to the voice
            if !isSetUp { mac.saved = nil }
            mac.hardware.isOwner = { await check.isSurelyOwner($0) }
            (session.unlocker, session.reply, Voice.isScreenLocked) = (mac.unlock, nil, { mac.locked != false })
            func hear(_ sound: ArraySlice<Float>) throws {
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
                buffer.frameLength = AVAudioFrameCount(frames)
                for (i, value) in sound.enumerated() { buffer.floatChannelData![0][i] = value + Float.random(in: -hum...hum) }
                voice.tap.ingest(buffer)
            }
            if fan > 0 { for _ in 0..<1200 { try hear([Float](repeating: 0, count: frames)[...]) } }   // it has been on for a minute
            let began = Date()
            for n in 0..<sound.count / frames {
                try hear(sound[n * frames..<(n + 1) * frames])
                try await Task.sleep(for: .seconds(max(0.001, Double((n + 1) * frames) / 24_000 - Date().timeIntervalSince(began))))
            }
            return mac
        }
        let asks = [("Hey Jarvis, unlock my Mac", silence: 1.6)]
        // Nothing else is done, not even for the owner; and nothing at all for others, or before it is set up.
        for (parts, speaker, isSetUp) in [([("Hey Jarvis, scroll down", silence: 1.2)], owner, true), (asks, others[0], true), (asks, owner, false)] {
            voice.stop()   // or a late look at what the one before said would count here
            voice.waitForName()
            let mac = try await say(parts, by: speaker, isSetUp: isSetUp), isTheirs = speaker == owner && isSetUp
            #expect(await AppControl.waitUntil(isTheirs ? 5 : 0) { mac.woken > 0 } == isTheirs, "the screen lights up as soon as the owner says its name")
            #expect(session.reply == nil || speaker != owner && session.reply == Unlock.needsVoice)
            #expect(mac.locked == true && mac.keys.isEmpty && mac.reads.isEmpty && !session.micOn && scene.requests.allSatisfy { $0 == "You: unlock my Mac" }, "\(parts[0].0) by \(speaker)")
        }
        // The rest may come after a short pause.
        let mac = try await say([("Hey Jarvis, unlock my Mac", silence: 0.35), ("and make a haiku", silence: 1.6)], by: owner)
        #expect(await AppControl.waitUntil(5) { !scene.requests.isEmpty })
        #expect(mac.locked == false && mac.entered == 1 && mac.leaked.isEmpty)
        #expect(scene.requests.map { $0.lowercased() }.contains { $0.contains("haiku") && !$0.contains("unlock") }, "\(scene.requests)")

        // The owner may also wait for the screen to light up before asking. Then nobody else can ask instead.
        for (speaker, opens) in [(others[0], false), (owner, true)] {
            session.phase = .idle
            _ = try await say([("Hey Jarvis", silence: 1.2)], by: owner)
            let mac = try await say([("unlock my Mac", silence: 1.6)], by: speaker)
            #expect(await AppControl.waitUntil(5) { mac.locked == !opens } && mac.keys.isEmpty == !opens, "\(speaker) asks after a pause")
        }

        // Other words may come first. And whoever wants something else, or was misunderstood, hears why nothing happens, but only the owner.
        scene.agent.interrupt()
        let speaker = Speaker.shared
        (settings.speakReplies, Speaker.volume) = (true, 0)
        for (parts, isOwner, opens) in [([("Hey Jarvis. Hello? Unlock my MacBook", silence: 1.6)], true, true), ([("Hey Jarvis, scroll down", silence: 2.5)], true, false),
                                        ([("Hey Jarvis", silence: 5.5)], true, false), ([("Hey Jarvis", silence: 6.5)], false, false)] {
            speaker.stop()
            session.phase = .idle
            let mac = try await say(parts, by: isOwner ? owner : others[0])
            #expect(await AppControl.waitUntil(isOwner ? 5 : 0) { speaker.isSpeaking } == isOwner, "\(parts[0].0), by the owner: \(isOwner)")
            #expect(mac.locked == !opens && session.reply == (opens ? Unlock.done : nil))
        }
        speaker.stop()
        (settings.speakReplies, Speaker.volume) = (false, 1)

        // A loud fan is no reason to wait for the end of the request forever, nor to take somebody else for the owner.
        for (speaker, opens) in [(others[0], false), (owner, true)] {
            session.phase = .idle
            let mac = try await say(asks, by: speaker, fan: 0.3)
            #expect(await AppControl.waitUntil(5) { mac.locked == !opens } && mac.keys.isEmpty == !opens, "\(speaker) with a fan")
        }

        // The bar is there without listening. "Bye Jarvis" puts it away all the same, but not on a locked Mac or when a stranger says it.
        for (speaker, isLocked, stays) in [(owner, true, true), (others[0], false, true), (owner, false, false)] {
            voice.stop()   // or a late look at the owner's goodbye would close it in the next one's turn
            voice.waitForName()
            (session.phase, session.isOpen) = (.idle, true)
            _ = try await say([("Bye Jarvis", silence: 1.2)], by: speaker, isLocked: isLocked)
            #expect(await AppControl.waitUntil(stays ? 0 : 5) { session.isOpen == stays && !session.micOn }, "\(speaker), locked: \(isLocked)")
        }
        _ = try await say([("Hi Jarvis", silence: 1.5)], by: owner, isLocked: false)
        #expect(await AppControl.waitUntil(20) { session.micOn }, "\(session.reply ?? "")")   // the first one takes a while
        session.isOpen = true
        _ = try await say([("Bye Jarvis", silence: 1.5)], by: owner, isLocked: false)
        #expect(await AppControl.waitUntil(5) { !session.micOn && !session.isOpen })

        // With the lid closed the owner has left an unlocked Mac: their voice still wakes it, and nobody else's does.
        Away.isUserGone = { true }
        for (speaker, wakes) in [(others[0], false), (owner, true)] {
            session.phase = .idle
            _ = try await say([("Hi Jarvis", silence: 1.5)], by: speaker, isLocked: false)
            #expect(await AppControl.waitUntil(wakes ? 5 : 0) { session.micOn } == wakes, "\(speaker) with the lid closed")
            #expect(voice.isCalledWhileGone == wakes)
        }
        _ = try await say([("Bye Jarvis", silence: 1.5)], by: owner, isLocked: false)
        #expect(await AppControl.waitUntil(5) { !session.micOn && !voice.isCalledWhileGone })
        // Nor does anybody's if it can't tell voices apart.
        settings.onlyMyVoice = false
        _ = try await say([("Hi Jarvis", silence: 1.5)], by: owner, isLocked: false)
        #expect(!session.micOn)
    }

    @MainActor @Test func byeAfterARequestDoesItFirst() async throws {
        let scene = try await PhoneScene(), session = scene.session
        defer { session.micOn = false; scene.end() }
        (session.isOpen, session.micOn) = (true, true)
        session.submit("make a haiku, bye Jarvis")
        #expect(await AppControl.waitUntil(5) { !scene.requests.isEmpty })
        #expect(!session.micOn && scene.requests.count == 1)
        (session.phase, session.isOpen, session.micOn) = (.idle, true, true)
        session.submit("okay thanks, bye Jarvis")
        #expect(!session.micOn && !session.isOpen && scene.requests.count == 1)
    }

    @MainActor @Test func lockingTheMacEndsListening() async throws {
        let scene = try await PhoneScene(), session = scene.session
        defer { session.micOn = false; scene.end() }
        session.micOn = true
        Voice.shared.screenWasLocked()
        #expect(!session.micOn)
        Voice.shared.screenWasLocked()   // nothing to end
        #expect(!session.micOn)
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
    /// As while listening: looked at every 0.4 s. `shown` is when the words appear, `end` when it noticed that somebody else goes on.
    func follow(_ samples: [Float], isRest: Bool = false) async -> (heard: OwnWords.Heard, isCut: Bool, shown: Double?, end: Double?) {
        let ear = OwnWords(isRest: isRest)
        var heard = OwnWords.Heard(), shown: Double?, end: Double?
        for upTo in Array(stride(from: 6_400, to: samples.count, by: 6_400)) + [samples.count] {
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
    (VoiceCheck.shared, AppSettings.shared.onlyMyVoice) = (check, true)
    defer { (VoiceCheck.shared, AppSettings.shared.onlyMyVoice) = (before, false) }
    var refused: [Double: [Bool]] = [:], sameSex: [Double: [Bool]] = [:], otherSex: [Double: [Bool]] = [:], alone: [(isObeyed: Bool, isCut: Bool, shown: Double?)] = [], strangersAlone: [(isObeyed: Bool, isShown: Bool, isUnsure: Bool)] = []
    var ownerUnlocks: [Double: [Bool]] = [:], othersUnlock: [Double: [Bool]] = [:], addedUnlocks: [Bool] = []
    var obeyed: [Double: [Bool]] = [:], ended: [Double: [Double]] = [:], ownCut: [Double: [Double]] = [:], othersCut: [Double: [Double]] = [:], rests: [Bool] = []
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
                for length in lengths where voice.count >= Int(length * 16_000) { voices[name, default: [:]][length, default: []].append(try await check.numbers(of: Array(voice.prefix(Int(length * 16_000))))) }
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
            // Unlocking the Mac: "unlock my Mac" takes about 1 s, with the name before it 2 s.
            for length in [1.2, 2] {
                func unlock(_ person: Person) async -> [Bool] {
                    var each: [Bool] = []
                    for voice in person.said.map(speech) where voice.count >= Int(length * 16_000) { each.append(await check.isSurelyOwner(Array(voice.prefix(Int(length * 16_000))))) }
                    return each
                }
                ownerUnlocks[length, default: []] += await unlock(owner)
                for other in people where other.name != owner.name { othersUnlock[length, default: []] += await unlock(other) }
            }
            for other in people where other.name != owner.name { addedUnlocks.append(await check.isSurelyOwner(Array(speech(owner.said[0]).prefix(32_000)) + [Float](repeating: 0, count: 6_400) + speech(other.said[0]).prefix(19_200))) }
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
                    for left in [1.0, 1.5, 2] where end.map({ Double(all.count) / 16_000 - $0 >= left }) == true { rests.append(await follow(Array(all.suffix(Int(left * 16_000))), isRest: true).heard.who.isObeyed) }
                    func cut(_ range: Range<Int>) -> Double {
                        let voiced = VoiceCheck.stretches(in: all).flatMap { Array($0.clamped(to: range)) }
                        guard let kept = heard.shares.first?.sound else { return 1 }
                        return Double(voiced.filter { abs(kept[$0]) < abs(all[$0]) / 3 }.count) / Double(max(1, voiced.count))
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
    for length in ownerUnlocks.keys.sorted() { print("UNLOCK \(length) s: owner refused \(share(ownerUnlocks[length]!.map { !$0 })), others let in \(share(othersUnlock[length]!))") }
    print("UNLOCK somebody else goes on after the owner: let in \(share(addedUnlocks))")
    #expect(!othersUnlock.values.joined().contains(true))
    let shown = alone.map { $0.shown ?? .infinity }.sorted()
    print("REQUEST alone: obeyed \(share(alone.map(\.isObeyed))), something left out \(share(alone.map(\.isCut))), shown after \(shown[shown.count / 2]) s (one in ten after \(shown[shown.count * 9 / 10]) s)")
    print("REQUEST by somebody else: obeyed \(share(strangersAlone.map(\.isObeyed))), in doubt \(share(strangersAlone.map(\.isUnsure))), ever shown \(share(strangersAlone.map(\.isShown)))")
    for pause in pauses {
        let ends = ended[pause]!.sorted()
        print("REQUEST and somebody else \(pause) s later: obeyed \(share(obeyed[pause]!)), left out: owner's \(percent(ownCut[pause]!)), other's \(percent(othersCut[pause]!)), ended \(String(format: "%.1f", ends[ends.count / 2])) s after they began, too early \(share(ends.map { $0 < 0 }))")
    }
    print("REQUEST the rest of what somebody else says after it has ended: obeyed \(share(rests))")
    #expect(Double(rests.filter { $0 }.count) / Double(max(1, rests.count)) < 0.02)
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
    let other = "Rocko (English (US))"   // as different from the owner as people are, and easy to understand
    let long = "make the text on this page bigger", remark = "did you see the game last night, it was really good"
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
            for upTo in Array(stride(from: 6_400, to: said.count, by: 6_400)) { _ = await ear.pick(from: Array(said.prefix(upTo))) }
            cost.append(work() - began)
            followed.append(await clock.measure { _ = await ear.words(in: said) })
        }
        print("SPEED \(String(format: "%.1f", Double(said.count) / 16_000)) s of speech: words alone \(words.sorted()[7]), with the voice \(both.sorted()[7]), after following it \(followed.sorted()[7]); following took the processor \(String(format: "%.0f", cost.sorted()[7])) ms")
    }
}
