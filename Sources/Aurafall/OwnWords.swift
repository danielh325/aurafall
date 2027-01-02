import Foundation
import FluidAudio

/// Follows a recording while it goes on: who of those that count says what, without everybody else in the room.
/// It works on the sound as it comes in, so there is little left to wait for at the end. To be asked by one task at a time.
@MainActor
final class OwnWords {
    /// What one of them says: the recording with only their voice in it, and where they speak.
    struct Share { let guest: String?, sound: [Float], stretches: [Range<Int>] }
    struct Heard {
        var who = VoiceCheck.Verdict.off
        /// Of everyone who counts and speaks. Empty if nobody does, or if everyone counts.
        var shares: [Share] = []
        /// They have said something, and now only others go on talking.
        var isOver = false
    }
    private struct Ear { let guest: String?, stream: VoiceFilter.Stream? }
    /// `strangers`: parts where it is certainly somebody else whose words were left out.
    private struct Found { let share: Share, who: VoiceCheck.Verdict, isSure: Bool, isCut: Bool, strangers: [Range<Int>] }
    private struct Part: Hashable { let guest: String?, range: Range<Int>, kind: Kind }
    /// The recording as it is, only this person's voice, and everything else.
    private enum Kind { case original, own, rest }

    private let check: VoiceCheck
    private let request: Bool
    /// Others were in the middle of a sentence when this began. A second of the rest can sound like somebody who counts, so then they have to be recognized for sure.
    private let isRest: Bool
    private var ears: [Ear]?
    private var known: [Part: [Float]] = [:]   // how parts of the recording sound
    /// Somebody who counts has been recognized, or everyone counts.
    private(set) var isOwner = false
    /// Somebody else's words were left out, so what the live recognizer heard has them too.
    private(set) var isCut = false
    private(set) var observation: VoiceCheck.Observation?

    /// With less said than `long`, it takes a better likeness than usual to show the words.
    private static let long = 2.0, sure: Float = 0.1
    /// Quieter than this share of what it was, a voice is gone.
    private static let gone: Float = 0.32
    /// Less than this share of the sound is nothing to speak of: the filter always changes it a little.
    private static let little: Float = 0.18
    // Measured with 40 people, also muffled, far away, next to a fan and with others talking.
    /// No more like them than this is somebody else, and than `stranger` for certain. From `own` on it is certainly them, and from `clear` on easy to tell from others.
    private static let foreign: Float = 0.25, stranger: Float = 0.15, own: Float = 0.35, clear: Float = 0.75
    /// From here on the filter was wrong to take something out.
    private static let wrong: Float = 0.5
    /// So much of others' talking makes a difference, and so long a silence of one's own ends a request while they go on.
    private static let someTalk = 0.3, ownPause = 0.6

    /// `former`: looked at an earlier part of the same sound, so what it filtered needn't be filtered again.
    init(_ check: VoiceCheck? = nil, isRest: Bool = false, following former: OwnWords? = nil, request: Bool = false) {
        (self.check, self.isRest, ears, self.request) = (check ?? .shared, isRest, former?.ears, request)
    }

    /// `start`: where in all that was heard the samples begin.
    func pick(from samples: [Float], at start: Int = 0) async -> Heard {
        observation = nil
        guard check.isOn else { isOwner = true; return Heard() }
        guard await check.load() else { isOwner = false; return Heard(who: .unsure) }
        return await listen(to: samples, at: start)
    }

    /// The same, also while everyone counts.
    func listen(to samples: [Float], at start: Int = 0) async -> Heard {
        if ears == nil {
            var new: [Ear] = []
            for person in check.people { new.append(Ear(guest: person.guest, stream: await check.stream(for: person.profiles))) }
            ears = new
        }
        let levels = AudioTap.levels(samples), loud = VoiceCheck.loud(levels: levels), second = Int(Dictation.sampleRate), frame = AudioTap.frame
        let talk = Self.talk(in: 0..<samples.count, levels: levels, loud: loud)
        var found: [Found] = []
        do { for ear in ears ?? [] { found.append(try await share(of: ear, in: samples, at: start, talk, levels: levels, over: loud)) } } catch {
            NSLog("Aurafall voice check: \(error)")
            isOwner = false
            return Heard(who: .unsure)
        }
        let speaking = found.filter { $0.who.isObeyed }, shares = speaking.map(\.share)
        guard !speaking.isEmpty else {
            let isUnsure = talk.isEmpty || found.contains { $0.who == .unsure }
            if !isUnsure { isOwner = false }
            return Heard(who: isUnsure ? .unsure : .someoneElse)
        }
        if speaking.contains(where: \.isSure) { isOwner = true }
        guard isOwner || !isRest else { return Heard(who: .someoneElse) }
        isCut = speaking.contains(where: \.isCut)
        let end = shares.compactMap(\.stretches.last?.upperBound).max() ?? 0
        var heard = Heard(who: speaking.count == 1 ? speaking[0].who : .several(shares.map(\.guest)), shares: shares)
        guard isCut, Double(samples.count - end) >= Self.ownPause * Double(second) else { return heard }
        let kept = shares.map { AudioTap.levels($0.sound) }
        let goOn = levels.indices.dropFirst(end / frame + 1).count { i in
            levels[i] > loud && kept.allSatisfy { $0[i] < levels[i] * Self.gone } &&
                found.allSatisfy { $0.strangers.contains { $0.contains(i * frame) } }
        }
        heard.isOver = Double(goOn * frame) >= Self.someTalk * Double(second)
        return heard
    }

    /// Look for a switch from sustained retained speech to sustained suppression.
    /// Silence contributes no votes. Locate the switch inside the gap, so a final
    /// consonant is kept even when the following speaker is much louder.
    static func handoff(original: [Float], filtered: [Float], loud: Float) -> Int? {
        let frame = AudioTap.frame
        guard original.count == filtered.count else { return nil }
        var score = 0, best = 0, cut = 0
        for i in original.indices where original[i] > loud {
            if filtered[i] < original[i] * gone {
                score -= 1
            } else {
                score += 1
                if score >= best { best = score; cut = i + 1 }
            }
        }
        // Each vote is 20 ms. Require evidence on both sides and reject a return
        // to the first speaker, even when most of the intervening speech was removed.
        guard best >= 15, best - score >= 12,
              let next = original.indices.dropFirst(cut).first(where: { original[$0] > loud }) else { return nil }
        // Do not discard a later turn by the original speaker.
        var retained = 0
        for i in next..<original.count where original[i] > loud {
            if filtered[i] >= original[i] * gone {
                retained += 1
                if retained >= 5 { return nil }
            } else {
                retained = max(0, retained - 1)
            }
        }
        return (cut + min(5, (next - cut) / 2)) * frame
    }

    /// The filter can retain a similar-sounding second voice. A quiet interval
    /// proposes a boundary, never a decision. Require a full new stretch of speech.
    static func pauseBoundary(_ levels: [Float], loud: Float) -> Int? {
        var quiet = 0, voiced = 0, longest = 0, boundary: Int?
        // Prefer a sustained pause to a dip between syllables of the next voice.
        for i in levels.indices.suffix(100).reversed() {
            if levels[i] < loud * 0.3 {
                quiet += 1
            } else {
                if quiet >= 3, quiet > longest, voiced >= 25, i >= 50 {
                    longest = quiet
                    boundary = (i + 1 + min(5, quiet / 2)) * AudioTap.frame
                }
                if levels[i] > loud { voiced += 1 }
                quiet = 0
            }
        }
        return boundary
    }

    /// Short clips can be ambiguous against the enrollment. For these, require
    /// both a close match before the break and a large change across the break.
    static func changedSpeaker(before: Float, after: Float, similarity: Float, suppressed: Bool, duration: Double) -> Bool {
        guard before >= own, after < foreign else { return false }
        if after < stranger && (suppressed || similarity < stranger) { return true }
        return duration >= 0.9 && before >= 0.5 && before - after >= 0.35 && similarity < foreign
    }

    private static func talk(in range: Range<Int>, levels: [Float], loud: Float) -> [(range: Range<Int>, count: Int)] {
        let frame = AudioTap.frame
        return parts(of: range).compactMap { part in
            let indices = (part.lowerBound / frame..<(part.upperBound + frame - 1) / frame).clamped(to: levels.indices)
            let count = levels[indices].count { $0 > loud } * frame
            return count > 0 ? (part, count) : nil
        }
    }

    /// What this person says in it, and whether it is them after all. `talk`: parts where anybody speaks, and how much.
    private func share(of ear: Ear, in samples: [Float], at start: Int, _ talk: [(range: Range<Int>, count: Int)], levels: [Float], over loud: Float) async throws -> Found {
        typealias Speech = (voice: [Float], count: Int)
        var sound = try await ear.stream?.hear(samples, from: start) ?? samples, own: [Speech] = [], others = own, strangers: [Range<Int>] = [], here: [Float]?
        let rest = zip(samples, sound).map(-), enough = Int(Dictation.sampleRate / 2), total = Double(talk.reduce(0) { $0 + $1.count }) / Dictation.sampleRate
        func voice(_ sound: [Float], _ range: Range<Int>, _ kind: Kind) async throws -> [Float] {
            let part = Part(guest: kind == .original ? nil : ear.guest, range: range, kind: kind)
            if let voice = known[part] { return voice }
            let voice = try await check.numbers(of: Array(sound[range]))
            known[part] = voice
            return voice
        }
        func average(_ parts: [Speech]) -> [Float] {
            VoiceModel.unit(parts.reduce([Float](repeating: 0, count: VoiceModel.size)) { sum, part in zip(sum, part.voice).map { $0 + $1 * Float(part.count) } })
        }
        func likeness(_ voice: [Float]) -> Float { max(check.likeness(voice, to: ear.guest), here.map { VoiceModel.likeness($0, voice) } ?? -1) }

        // A fixed window straddling two speakers can erase the owner's last words
        // or restore the next voice. Require independent speaker evidence on both
        // sides before splitting. Leave overlapping speech to the filter.
        var ranges = talk
        if ear.stream != nil, samples.count >= 3 * enough {
            let change = Self.handoff(original: levels, filtered: AudioTap.levels(sound), loud: loud)
            if let cut = change ?? Self.pauseBoundary(levels, loud: loud),
               cut >= enough * 2, (enough...4 * enough).contains(samples.count - cut) {
                let next = try await voice(samples, cut..<samples.count, .original)
                if likeness(next) < Self.foreign {
                    let before = try await voice(samples, max(0, cut - enough * 4)..<cut, .original)
                    if Self.changedSpeaker(before: likeness(before), after: likeness(next),
                                           similarity: VoiceModel.likeness(before, next), suppressed: change != nil,
                                           duration: Double(samples.count - cut) / Dictation.sampleRate) {
                        ranges = Self.talk(in: 0..<cut, levels: levels, loud: loud)
                        sound.replaceSubrange(cut..., with: repeatElement(0, count: samples.count - cut))
                        strangers.append(cut..<samples.count)
                    }
                }
            }
        }
        /// How it sounds as it is, and what the filter leaves and takes out, if that is anything.
        var parts: [(range: Range<Int>, count: Int, all: [Float], left: [Float], rest: [Float]?)] = []
        for (range, count) in ranges {
            let all = try await voice(samples, range, .original), isTouched = AudioTap.level(rest[range]) > AudioTap.level(samples[range]) * Self.little
            parts.append((range, count, all, isTouched ? try await voice(sound, range, .own) : all, isTouched ? try await voice(rest, range, .rest) : nil))
        }
        /// The filter often takes somebody who is muffled, far away or in a noise for another person. Then what it takes out sounds like them, and more so than what it leaves.
        func isWhole(_ all: [Float], _ left: [Float], _ rest: [Float]?) -> Bool {
            guard let rest else { return true }
            return likeness(all) >= Self.foreign && likeness(all) - likeness(left) + 2 * likeness(rest) >= Self.wrong
        }
        // Where they are easy to recognize shows how they sound in this very recording, and that helps with the rest of it.
        let clear = parts.filter { $0.count >= enough && likeness($0.all) >= Self.own && isWhole($0.all, $0.left, $0.rest) }.map { ($0.all, $0.count) }
        if !clear.isEmpty { here = average(clear) }
        let isClear = here != nil || parts.contains { likeness($0.left) >= Self.clear }
        for (range, count, all, left, rest) in parts {
            let isWhole = isWhole(all, left, rest)
            if isWhole { sound.replaceSubrange(range, with: samples[range]) }
            let what = isWhole ? all : left, said = isWhole ? count : AudioTap.levels(Array(sound[range])).filter { $0 > loud }.count * AudioTap.frame
            let isUnlike = said > 0 && (said >= enough || !isWhole) && likeness(what) < Self.foreign   // a short word by itself is hard to tell
            // Unless they are clear in another part, what the filter left stays: it knows their voice too. But it is no sign of who this is.
            let isForeign = isUnlike && (isWhole || isClear)
            if isForeign { sound.replaceSubrange(range, with: repeatElement(0, count: range.count)) } else if said > 0, !isUnlike { own.append((what, said)) }
            let out = (isWhole ? [] : [(rest ?? all, count)]) + (isForeign ? [(what, said)] : [])
            if !out.isEmpty, out.allSatisfy({ likeness($0.0) < Self.stranger }) { strangers.append(range) }
            others += out
        }
        /// Taken together, how much they are like this person. What little is left of a long recording can sound like them by chance.
        func verdict(_ parts: [Speech]) -> (who: VoiceCheck.Verdict, isSure: Bool) {
            guard !parts.isEmpty else { return (.someoneElse, false) }
            let voice = average(parts), said = Double(parts.reduce(0) { $0 + $1.count }) / Dictation.sampleRate, seconds = max(said, min(total, Self.long))
            let who = request && !isRest && others.isEmpty && strangers.isEmpty
                ? check.requestVerdict(on: voice, lasting: seconds, of: ear.guest)
                : check.verdict(on: voice, lasting: seconds, of: ear.guest)
            return (who, said >= Self.long && !isRest || check.likeness(voice, to: ear.guest) >= VoiceCheck.needed(for: seconds) + Self.sure)
        }
        var (who, isSure) = verdict(own)
        if who == .someoneElse, verdict(others).who != .someoneElse { who = .unsure }
        if request, who == .owner, !isRest, others.isEmpty, strangers.isEmpty {
            observation = check.observation(own)
        }
        return Found(share: Share(guest: ear.guest, sound: sound, stretches: VoiceCheck.stretches(in: sound, over: loud)), who: who, isSure: isSure, isCut: !others.isEmpty || !strangers.isEmpty, strangers: strangers)
    }

    /// Long speech 2 s at a time, as somebody else may go on where one stops, without a pause.
    static func parts(of stretch: Range<Int>) -> [Range<Int>] {
        let length = Int(2 * Dictation.sampleRate), count = max(1, (stretch.count + length / 2) / length)   // a rest of less than 1 s stays with the part before it
        return (0..<count).map { stretch.lowerBound + $0 * length..<($0 == count - 1 ? stretch.upperBound : stretch.lowerBound + ($0 + 1) * length) }
    }

    // One utterance only. Reuse transcription when all the added samples are
    // below the noise floor. Even a single possible consonant triggers a new read.
    private var prior: (audio: [Float], text: String, isWhole: Bool)?
    static func unchanged(_ before: [Float], _ after: [Float]) -> Bool {
        !before.isEmpty && after.count >= before.count && after.count - before.count <= 8000 &&
            after.dropFirst(before.count).allSatisfy { abs($0) < 0.0001 } &&
            after.prefix(before.count).elementsEqual(before)
    }
    private func transcript(_ samples: [Float], isHasty: Bool) async -> String? {
        if let prior, prior.isWhole || isHasty, Self.unchanged(prior.audio, samples) {
            Performance.trace.emitEvent("ReusedTranscript")
            return prior.text
        }
        let end = Performance.span("Transcription")
        defer { end() }
        let listens = ChineseSpeech.shared.isListening
        // Both at once. In a hurry, Mandarin is only looked at if it was spoken last or the first one wrote Chinese, so English is as quick as ever.
        let early = listens && (!isHasty || Self.wasMandarin) ? Task { try? await ChineseSpeech.hear(samples) } : nil
        let english: String?
        if let hear = Self.english { english = await hear(samples) }
        else { english = await Dictation.shared.transcribe(samples, reuse: windows) }
        // Nor does "scroll down" wait for it.
        guard listens, early != nil || LanguageGuess.isChinese(english ?? ""), !Session.shared.isInstant(english ?? "") || LanguageGuess.isChinese(english ?? "") else {
            early?.cancel()
            if let english, !Task.isCancelled { prior = (samples, english, !listens || !isHasty) }
            return english
        }
        let heard = if let early { await early.value } else { try? await ChineseSpeech.hear(samples) }
        let mandarin = heard.flatMap { LanguageGuess.mandarin($0, unlike: english) }, result = mandarin ?? english
        if result != nil, !Task.isCancelled { Self.wasMandarin = mandarin != nil }
        if let result, !Task.isCancelled { prior = (samples, result, true) }
        return result
    }
    /// Whoever speaks it probably goes on in it.
    static var wasMandarin = false
    // Scoped to this utterance. An exact PCM match is required, including after speaker filtering.
    private let windows = CohereWindowReuseContext(maximumEntries: 4)
    static var english: (([Float]) async -> String?)?   // tests put their own in its place

    /// This decision only yields the floor. The full request goes through normal
    /// separation and verification before anything can run. A strong match on
    /// echo-cancelled audio needn't wait for a second pass through the filter.
    func interruption(in samples: [Float], at start: Int) async -> (text: String?, matches: Bool) {
        async let words = transcript(samples, isHasty: true)
        if !check.isOn { return await (words, true) }
        if let match = await check.report(on: samples), !match.isOther,
           match.like >= max(Self.own, match.needed + Self.sure) {
            return await (words, true)
        }
        let heard = await pick(from: samples, at: start)
        // A short uncertain sample can change verdict when more speech arrives.
        // Only hand over once the speaker meets the stronger live-caption margin.
        return await (words, heard.who.isObeyed && isOwner)
    }

    /// What was said and by whom, without what everybody else says. "Stop" counts from anyone, so if nobody counts it is their words.
    func words(in said: [Float], by hear: @escaping ([Float]) async throws -> String?) async throws -> (text: String?, who: VoiceCheck.Verdict) {
        // Both at once, unless others were already talking a moment ago.
        let isFirst = !isCut
        async let all = isFirst ? try await hear(said) : nil
        let own = await pick(from: said)
        VoiceCheck.phone?.leftOut = isCut
        VoiceCheck.phone?.observation = own.who == .owner && !isCut ? observation : nil
        if isCut || own.shares.count > 1, !own.shares.isEmpty { return (try await own.words(by: hear), own.who) }
        return (isFirst ? try await all : try await hear(said), own.who)
    }
    /// `isHasty`: only the first look, and another one follows.
    func words(in said: [Float], isHasty: Bool = false) async -> (text: String?, who: VoiceCheck.Verdict) {
        do { return try await words(in: said) { await self.transcript($0, isHasty: isHasty) } } catch { return (nil, .off) }   // it never throws
    }
}

extension OwnWords.Heard {
    /// Where each of them speaks, in turn. Somebody's words are only taken apart where they pause and another begins.
    var turns: [(guest: String?, range: Range<Int>, sound: ArraySlice<Float>)] {
        let begins = shares.flatMap { share in share.stretches.map { (share.guest, $0.lowerBound) } }
        return shares.flatMap { share in
            share.stretches.reduce(into: [Range<Int>]()) { turns, next in
                if let last = turns.last, !begins.contains(where: { $0.0 != share.guest && last.upperBound..<next.lowerBound ~= $0.1 }) { turns[turns.count - 1] = last.lowerBound..<next.upperBound } else { turns.append(next) }
            }.map { (share.guest, $0, share.sound[$0]) }
        }.sorted { $0.1.lowerBound < $1.1.lowerBound }
    }

    /// If more than one of them speaks, with their names: "Me: open Notes", "Sam: and add milk".
    func words(by hear: ([Float]) async throws -> String?) async rethrows -> String? {
        guard shares.count > 1 else { return shares.isEmpty ? nil : try await hear(shares[0].sound) }
        var lines: [String] = []
        for turn in turns { if let text = try await hear(Array(turn.sound)), !text.isEmpty { lines.append("\(turn.guest ?? "Me"): \(text)") } }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
