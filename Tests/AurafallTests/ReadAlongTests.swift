import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Aurafall

private let sentences = ["The morning train was late again, so we walked along the river.", "Please bring three warm jackets and a bottle of water."]   // 12 and 10 words

private func gap(_ seconds: Double) -> [Float] { (0..<Int(seconds * 16_000)).map { _ in Float.random(in: -0.0005...0.0005) } }

@Test func wordsLightUpAsTheyAreRead() {
    let new = ReadAlong(sentences)
    #expect(new.total == 22 && new.read == 0 && new.finished == 0)
    for (heard, read) in [
        ("", 0), ("the", 1), ("The morning train", 3),
        ("The mourning train was late", 5),                                   // misheard
        ("um okay the morning", 2),                                           // something else first
        ("the hidden", 1),                                                    // "the" also comes later in the sentence
        ("the morning the morning train", 3),                                 // began again
        ("The morning train was late again so we walked along the river please bring 3 warm", 16),   // no pause between them
    ] { #expect(new.hearing(heard).read == read, "\(heard)") }

    let halfway = new.hearing("The morning train was late")
    #expect(halfway.hearing("The morning").read == 5)   // live text changes its mind, but a word that was read stays read
    #expect(halfway.read(in: 0) == 5 && halfway.read(in: 1) == 0 && !halfway.endsWithPause(after: 0))
}

@Test func aSentenceIsDoneWhateverWasUnderstood() {
    let new = ReadAlong(sentences), first = "The morning train was late again so we walked along the"
    let lastMissing = new.hearing(first + " liver")
    #expect(lastMissing.read == 11 && lastMissing.finished == 1 && lastMissing.endsWithPause(after: 0))
    let allOfIt = new.hearing(first + " river")
    #expect(allOfIt.endsWithPause(after: 0) && !allOfIt.endsWithPause(after: 1))
    // A strong accent: a pause has to be enough, or reading would never go on.
    #expect(new.endsWithPause(after: 0) && new.hearing("Today was it late again so we will").endsWithPause(after: 0))
    let done = lastMissing.finishing(1)
    #expect(done.read(in: 0) == 12 && done.read(in: 1) == 0)
    #expect(done.hearing(first + " liver please bring").read == 14)

    let nothing = new.hearing("a b c d e f g h i j k l").finishing(1)   // none of it understood
    #expect(nothing.read == 12 && nothing.hearing("a b c d e f g h i j k l please bring three").read == 15)
    #expect(new.finishing(0).read == 0 && done.finishing(1).read == 12 && done.finishing(2).read == 22)
}

@Test func sentencesReadWithoutAPauseAreTakenApart() {
    let quiet = [Float](repeating: 0.001, count: 32_000), said = (0..<64_000).map { sin(Float($0) * 0.1) * 0.2 }
    let parts = VoiceCheck.parts(of: quiet + said + quiet, lengths: [20, 20])
    #expect(parts.count == 2 && parts.allSatisfy { abs($0.count - 33_600) < 1_000 && AudioTap.level($0) > 0.1 })
    #expect(VoiceCheck.parts(of: quiet + said + quiet, lengths: [10, 30]).map { Int((Double($0.count) / 16_800).rounded()) } == [1, 3])   // a short one and a long one
    #expect(VoiceCheck.parts(of: said, lengths: [5]) == [said] && VoiceCheck.parts(of: quiet, lengths: []) == [quiet])
}

extension SharedAgentTests {
    /// With real speech and Apple's live text, at the speed it is said. What was recorded also has to be enough to know the reader.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
    func e2eReadingAloudLightsUpTheWords() async throws {
        let all = VoiceCheckSettings.sentences, halves = ["Please bring three warm", "jackets and a bottle of water."], request = "make the text on this page bigger"
        let (american, irish, indian, stranger) = ("Samantha", "Moira", "Rishi", "Albert")   // the first three sound somewhat related, which people don't
        await record(all.flatMap { [(american, 175, $0), (indian, 175, $0)] } + halves.map { (indian, 175, $0) } + [(irish, 175, all.joined(separator: " "))] + [american, irish, indian, stranger].map { ($0, 175, request) })
        let slowly = try all.flatMap { try spoken($0, by: american) + gap(1.5) }, straight = try spoken(all.joined(separator: " "), by: irish), parts = try all.map { try spoken($0, by: indian) }
        let hesitantly = try parts[0] + gap(1.5) + spoken(halves[0], by: indian) + gap(1.2) + spoken(halves[1], by: indian) + gap(1.5) + parts[2] + gap(1.5) + parts[3]
        async let first = read("a pause after each", slowly), second = read("no pause", straight), third = read("a pause inside one", hesitantly)
        for (heard, reader) in try await [(first, american), (second, irish), (third, indian)] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aurafall-read-\(UUID().uuidString)"), check = VoiceCheck(folder: folder)
            defer { try? FileManager.default.removeItem(at: folder) }
            try await check.learn(heard, microphone: "Mac")
            #expect(await check.judge(try spoken(request, by: reader)) == .owner, "\(reader)")
            #expect(await check.judge(try spoken(request, by: stranger)) != .owner, "stranger for \(reader)")
        }
    }

    /// A part of a round has two words next to twenty, and each has to end up in its own recording. In Mandarin nothing follows along.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AURAFALL_E2E"] == "1"))
    func e2eShortAndLongSentencesAreToldApart() async throws {
        let part = [VoiceSentence.Size.short, .medium, .long, .short].enumerated().map { VoiceSentence.english[$1]![$0] }, mandarin = [VoiceSentence.Size.short, .medium, .long].map { VoiceSentence.mandarin[$0]![0] }
        await record(part.map { ("Samantha", 175, $0.text) } + mandarin.map { ("Tingting", 175, $0.text) })
        #expect(await Dictation.shared.load())
        let slowly = try part.flatMap { try spoken($0.text, by: "Samantha") + gap(1.3) }, chinese = try mandarin.flatMap { try spoken($0.text, by: "Tingting") + gap(1.6) }
        async let first = read("short and long", slowly, part, steps: 20), second = read("Mandarin", chinese, mandarin, steps: 3)
        let (heard, other) = try await (first, second)
        for (sentence, sound) in zip(part, heard) {
            let text = await Dictation.shared.transcribe(sound) ?? ""
            #expect(VoiceTraining.share(of: sentence.text, in: text) > 0.7, "\(sentence.text) → \(text)")
        }
        #expect(zip(mandarin, other).allSatisfy { sentence, sound in Double(VoiceCheck.stretches(in: sound).reduce(0) { $0 + $1.count }) >= VoiceTraining.shortest(sentence.size) * 16_000 })
    }

    @MainActor private func read(_ name: String, _ said: [Float], _ sentences: [VoiceSentence] = VoiceCheckSettings.sentences.map { VoiceSentence(text: $0, size: .medium, isMandarin: false) }, steps least: Int = 30) async throws -> [[Float]] {
        let tap = AudioTap(), clock = ContinuousClock(), format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        var reading = ReadAlong([]), steps: [(at: Double, read: Int)] = [], began: ContinuousClock.Instant?, feeding: Task<Void, Error>?
        defer { feeding?.cancel() }
        let shown = Binding { reading } set: { new in
            if new.read != reading.read, let began { steps.append(((clock.now - began) / .seconds(1), new.read)) }
            reading = new
        }
        let heard = try await VoiceCheck.readAloud(shown, sentences, to: tap) {
            began = clock.now
            feeding = Task.detached {
                let sound = gap(0.5) + said + gap(4), start = clock.now
                for at in stride(from: 0, to: sound.count - 800, by: 800) {
                    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 800)!
                    buffer.frameLength = 800
                    for i in 0..<800 { buffer.floatChannelData![0][i] = sound[at + i] }
                    try await clock.sleep(until: start + .seconds(Double(at) / 16_000))
                    tap.ingest(buffer)
                }
            }
        }
        let took = began.map { (clock.now - $0) / .seconds(1) } ?? 0
        print("\(name): \(String(format: "%.1f s of sound, done after %.1f s;", 0.5 + Double(said.count) / 16_000, took))", steps.map { String(format: "%.1f:%d", $0.at, $0.read) }.joined(separator: " "))
        #expect(heard.count == sentences.count && zip(sentences, heard).allSatisfy { Double($1.count) > VoiceTraining.shortest($0.size) * 16_000 }, "\(name)")
        #expect(reading.read == reading.total && steps.count >= least, "\(name): lit up in \(steps.count) steps")
        #expect(sentences.contains(where: \.isMandarin) || zip(steps, steps.dropFirst()).allSatisfy { $1.read - $0.read <= 3 }, "\(name)")   // word by word, not a sentence at a time
        return heard
    }
}
