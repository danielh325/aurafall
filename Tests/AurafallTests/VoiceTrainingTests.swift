import Foundation
import Testing
@testable import Aurafall

private func emptyFolder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("aurafall-training-\(UUID().uuidString)") }
/// A voice this much like the first direction; `side` is what else is in it.
private func voice(_ likeness: Float, side: Int = 1) -> [Float] { (0..<192).map { $0 == 0 ? likeness : $0 == side ? sqrt(1 - likeness * likeness) : 0 } }

@Test func everyRoundHasOtherSentences() {
    #expect(VoiceSentence.english.values.allSatisfy { $0.count == 20 } && VoiceSentence.mandarin.values.allSatisfy { $0.count == 6 })
    let all = (VoiceSentence.english.values.flatMap { $0 } + VoiceSentence.mandarin.values.flatMap { $0 }).map(\.text)
    #expect(Set(all).count == all.count && !all.contains { $0.contains("\n") })
    for (size, words) in [(VoiceSentence.Size.short, 2...4), (.medium, 6...10), (.long, 16...26)] {
        for sentence in VoiceSentence.english[size]! { #expect(words.contains(sentence.text.split(separator: " ").count), "\(sentence.text)") }
    }
    for withMandarin in [false, true] {
        var used: [String] = [], before: Set<String> = []
        for _ in 0..<12 {
            let round = VoiceSentence.round(withMandarin: withMandarin, used: &used), texts = (round.lessons + round.tests).map(\.text)
            #expect(round.lessons.count == (withMandarin ? 16 : 12) && round.tests.count == 4 && Set(texts).count == texts.count)
            #expect((round.lessons + round.tests).contains(where: \.isMandarin) == withMandarin)
            for size in [VoiceSentence.Size.short, .medium, .long] { #expect(round.lessons.count { $0.size == size } >= 4) }
            #expect(before.isDisjoint(with: (round.lessons + round.tests).filter { !$0.isMandarin }.map(\.text)))
            before = Set(texts)
        }
    }
}

/// What was recorded through a phone helps with that phone only, never with the Mac's microphone or with unlocking.
@MainActor @Test func aPhonesRecordingCountsOnlyForThatPhone() async throws {
    let folder = emptyFolder(), check = VoiceCheck(folder: folder)
    defer { try? FileManager.default.removeItem(at: folder) }
    let mac = VoiceCheck.Profile(microphone: "Mac", voice: voice(1)), phone = VoiceCheck.Profile(microphone: "Redmi", voice: voice(0.5), isPhone: true)
    try check.save([mac])
    let fingerprint = check.fingerprint, muffled = voice(0.25)   // too little for three seconds
    try check.save([mac, phone])
    #expect(VoiceCheck(folder: folder).profiles == [mac, phone] && check.fingerprint == fingerprint)
    #expect(check.verdict(on: muffled, lasting: 3) != .owner)
    #expect(VoiceCheck.$phone.withValue(PhoneEar("Redmi")) { check.verdict(on: muffled, lasting: 3) } == .owner)
    #expect(VoiceCheck.$phone.withValue(PhoneEar("Other")) { check.verdict(on: muffled, lasting: 3) } != .owner)
    // Somebody else on the same phone.
    #expect(VoiceCheck.$phone.withValue(PhoneEar("Redmi")) { check.verdict(on: voice(0.05, side: 2), lasting: 3) } == .someoneElse)
    try check.save([phone])
    #expect(!check.isOwnerKnown)
}

/// Read by the Mac's own voices, with the real model.
extension SharedAgentTests {
    @MainActor @Test func aPhoneTrainsTheVoice() async throws {
        let scene = try await PhoneScene(), before = VoiceCheck.shared, settings = AppSettings.shared, kept = (settings.onlyMyVoice, settings.readsMandarin, settings.readSentences), hear = scene.link.hear
        let check = try await ownersCheck()
        defer {
            for profile in check.profiles { try? check.forget(profile) }
            (VoiceCheck.shared, scene.link.hear) = (before, hear)
            (settings.onlyMyVoice, settings.readsMandarin, settings.readSentences) = kept
            scene.end()
        }
        let phone = try scene.pair("Redmi"), owner = "Samantha", stranger = "Albert"
        func ask(_ path: String, _ headers: [String: String] = [:], _ body: Data = Data(), method: String = "POST") async throws -> [String: Any] { try await scene.ask(method, path, phone.token, headers, body, for: 40).json }
        VoiceCheck.shared = VoiceCheck(folder: emptyFolder())
        #expect(try await ask("/v1/voice", method: "GET")["status"] as? String == "macFirst")   // the Mac has to know them first
        #expect(try await ask("/v1/voice/begin", [:], Data(#"{"owner":true}"#.utf8))["status"] as? String == "macFirst")
        VoiceCheck.shared = check
        #expect(try await scene.ask("POST", "/v1/voice/begin", phone.token, [:], Data(#"{"mandarin":false}"#.utf8)).status == 400)   // nobody has checked who holds the phone

        func train(by reader: String, slip: Int? = nil) async throws -> (outcome: String, known: Int) {
            let round = try await ask("/v1/voice/begin", [:], Data(#"{"owner":true,"mandarin":false}"#.utf8)), id = try #require(round["id"] as? String)
            let texts = try #require(round["sentences"] as? [[String: Any]]).compactMap { $0["text"] as? String }, lessons = try #require(round["lessons"] as? Int)
            #expect(texts.count == 16 && lessons == 12)
            await record(texts.flatMap { [(reader, 175, $0), (stranger, 175, $0)] })
            func read(_ n: Int, by who: String) async throws -> [String: Any] {
                scene.link.hear = { _ in texts[n] }
                return try await ask("/v1/voice/sentence", ["X-Training": id, "X-Index": "\(n)", "Content-Type": "audio/wav"], Wave.encode(try spoken(texts[n], by: who), rate: 16_000))
            }
            // Something else was said, and nothing at all.
            scene.link.hear = { _ in "completely different words" }
            let sound = Wave.encode(try spoken(texts[0], by: reader), rate: 16_000), at = ["X-Training": id, "X-Index": "0", "Content-Type": "audio/wav"]
            #expect(try await ask("/v1/voice/sentence", at, sound)["why"] as? String == "words")
            #expect(try await ask("/v1/voice/sentence", at, Wave.encode([Float](repeating: 0, count: 16_000), rate: 16_000))["why"] as? String == "quiet")
            for n in 0..<lessons { #expect(try await read(n, by: n == slip ? stranger : reader)["status"] as? String == "ok") }
            /// As a phone does it: this takes longer than it waits, so it hangs up and asks again.
            func learn() async throws -> [String: Any] {
                let early = try await scene.ask("POST", "/v1/voice/learn", phone.token, ["X-Training": id], for: 1).json
                return early.isEmpty ? try await scene.ask("POST", "/v1/voice/learn", phone.token, ["X-Training": id], for: 120).json : early
            }
            var learned = try await learn()
            if let slip {   // only that one is read again
                #expect(learned["status"] as? String == "again" && learned["which"] as? [Int] == [slip])
                _ = try await read(slip, by: reader)
                learned = try await learn()
            }
            guard learned["status"] as? String == "ok" else { return (learned["status"] as? String ?? "", 0) }
            var known = 0
            for n in lessons..<texts.count where try await read(n, by: reader)["now"] as? Bool == true { known += 1 }
            return ("ok", known)
        }
        // Nobody else becomes the owner this way.
        let others = try await train(by: "Fred")
        #expect(others.outcome == "different" && !check.profiles.contains { $0.isPhone == true })
        let mine = try await train(by: owner, slip: 5)
        #expect(mine.outcome == "ok" && mine.known == 4)
        #expect(check.profiles.filter { $0.isPhone == true }.map(\.microphone) == ["Redmi"] && check.profiles.last?.rounds == 1)
        #expect(try await train(by: owner).known == 4 && check.profiles.count == 2 && check.profiles.last?.rounds == 2)   // another round adds to it
        #expect(try await scene.ask("POST", "/v1/voice/learn", phone.token, ["X-Training": UUID().uuidString]).status == 409)
        #expect(try await ask("/v1/voice", method: "GET")["isKnown"] as? Bool == true && scene.requests.isEmpty)
    }
}
