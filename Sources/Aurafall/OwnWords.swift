import Foundation

/// Follows one request while it is being spoken: whose it is, and which parts somebody else says meanwhile.
/// It looks at each part of the speech as soon as it can, so there is nothing left to wait for at the end.
@MainActor
final class OwnWords {
    struct Heard {
        var who = VoiceCheck.Verdict.off
        /// The recording, silent where somebody else speaks.
        var samples: [Float]
        /// The owner has said something, and now somebody else goes on talking.
        var isOver = false
    }
    private struct Part {
        let range: Range<Int>, voice: [Float], who: VoiceCheck.Verdict
        var seconds: Double { Double(range.count) / Dictation.sampleRate }
    }
    /// True once the owner has been recognized, or when "Only my voice" is off.
    private(set) var isOwner = false
    /// Somebody else's words were left out, so what the live recognizer heard has them too.
    private(set) var isCut = false
    private var seen: [Int: Part] = [:]   // by where it begins
    /// So much speech is enough to be certain. A single shorter remark that sounds like somebody else is too often the owner's.
    private static let enough = 1.5
    /// Until as much was said as `long`, it takes a better likeness than usual to show the words or to obey the little that is left of them.
    private static let long = 2.0, short = 1.0, sure: Float = 0.1

    func pick(from samples: [Float]) async -> Heard {
        let check = VoiceCheck.shared
        guard check.isOn, await check.load(), let model = check.model else { isOwner = true; return Heard(samples: samples) }
        var parts: [Part] = []
        for range in VoiceCheck.stretches(in: samples).flatMap(Self.parts) {
            if let known = seen[range.lowerBound], known.range == range || known.who == .owner && known.seconds >= Self.enough {
                parts.append(Part(range: range, voice: known.voice, who: known.who))
                continue
            }
            do {
                let voice = try await model.numbers(of: Array(samples[range]))
                parts.append(Part(range: range, voice: voice, who: check.verdict(on: voice, lasting: Double(range.count) / Dictation.sampleRate)))
            } catch {
                NSLog("Aurafall voice check: \(error)")
                return Heard(samples: samples)
            }
            seen[range.lowerBound] = parts.last
        }
        let unlike = parts.filter { $0.who == .someoneElse }, isSomebodyThere = unlike.reduce(0) { $0 + $1.seconds } >= Self.enough
        /// With somebody else there, what could be either's goes to whom it sounds more like.
        func isTheirs(_ part: Part) -> Bool {
            guard isSomebodyThere else { return false }
            if part.who == .someoneElse, part.seconds >= Self.enough { return true }
            let isOwners = part.who == .owner
            return unlike.contains { $0.range != part.range && (!isOwners || $0.seconds >= Self.enough) && VoiceModel.likeness($0.voice, part.voice) > check.likeness(part.voice) + (isOwners ? 0 : 0.1) }
        }
        let own = parts.filter { !isTheirs($0) }, others = parts.filter(isTheirs), seconds = own.reduce(0) { $0 + $1.seconds }
        let average = VoiceModel.unit(own.reduce([Float](repeating: 0, count: VoiceModel.size)) { sum, part in zip(sum, part.voice).map { $0 + $1 * Float(part.seconds) } })
        let isSure = check.likeness(average) >= VoiceCheck.needed(for: seconds) + Self.sure
        var who = own.isEmpty ? parts.isEmpty ? .unsure : .someoneElse : check.verdict(on: average, lasting: seconds)
        if who == .owner, !others.isEmpty, seconds < Self.short, !isSure { who = .unsure }   // the little that is left may be the other's as well
        if who == .owner, seconds >= Self.long || isSure { isOwner = true } else if who == .someoneElse { isOwner = false }
        isCut = !others.isEmpty
        guard isCut else { return Heard(who: who, samples: samples) }
        var quiet = samples
        for part in others { quiet.replaceSubrange(part.range, with: repeatElement(0, count: part.range.count)) }
        return Heard(who: who, samples: quiet, isOver: who == .owner && parts.last.map(isTheirs) == true)
    }

    /// Long speech 2 s at a time, as somebody else may go on where the owner stops, without a pause.
    private static func parts(of stretch: Range<Int>) -> [Range<Int>] {
        let length = Int(2 * Dictation.sampleRate), count = max(1, (stretch.count + length / 2) / length)   // a rest of less than 1 s stays with the part before it
        return (0..<count).map { stretch.lowerBound + $0 * length..<($0 == count - 1 ? stretch.upperBound : stretch.lowerBound + ($0 + 1) * length) }
    }

    /// What was said and by whom. What somebody else says is left out, except for a "stop".
    func words(in said: [Float]) async -> (text: String?, who: VoiceCheck.Verdict) {
        async let picked = pick(from: said)
        let all = await Dictation.shared.transcribe(said), own = await picked
        guard isCut, own.who == .owner, !Session.shared.asksToStop(all ?? "") else { return (all, own.who) }
        return (await Dictation.shared.transcribe(own.samples), own.who)
    }
}
