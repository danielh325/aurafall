import CryptoKit
import Foundation
import OSLog

/// Whose voice unlocks the Mac. In any doubt the answer is no: the owner can say it again, or type the password.
extension VoiceCheck {
    /// How much like the owner all of it has to sound, and how many seconds they have to talk. Measured with 40 people: 1 of 30,000 strangers
    /// got through with one second and none with two. The owner has to say it again 1 time in 10 with one second and 1 in 20 with two.
    private nonisolated static func sure(for seconds: Double) -> Float { seconds < 2 ? 0.45 : 0.5 }
    private nonisolated static let enough = 1.0
    /// Each part of it has to as well, by this much more than for other requests, or somebody could add the words to what the owner was saying.
    /// Shorter ones are a cough or a door.
    private nonisolated static let more: Float = 0.1, shortest = 0.5

    /// Much stricter than `judge`, and no if it can't be told: not turned on, nothing recorded, or the model doesn't work.
    /// What was recorded through a phone doesn't count here: with that, a stranger on the same phone would get through more often.
    func isSurelyOwner(_ samples: [Float]) async -> Bool { await Self.$phone.withValue(nil) { await isOwnerBeyondDoubt(samples) } }
    private func isOwnerBeyondDoubt(_ samples: [Float]) async -> Bool {
        guard isOn, await load() else { return false }
        func seconds(_ count: Int) -> Double { Double(count) / Dictation.sampleRate }
        let parts = Self.stretches(in: samples).flatMap(OwnWords.parts), speech = parts.flatMap { samples[$0] }
        guard seconds(speech.count) >= Self.enough else { return false }
        do {
            for part in parts where seconds(part.count) >= Self.shortest {
                guard likeness(try await numbers(of: Array(samples[part]))) >= Self.needed(for: seconds(part.count)) + Self.more else { return false }
            }
            return likeness(try await numbers(of: speech)) >= Self.sure(for: seconds(speech.count))
        } catch {
            NSLog("Aurafall voice check: \(error)")
            return false
        }
    }

    /// Changes with every change to the owner's recorded voice. The file with it isn't protected from other programs, so `Unlock` keeps this in the keychain.
    var fingerprint: String {
        var hash = SHA256()
        for profile in profiles.filter({ $0.guest == nil && $0.isPhone != true }).sorted(by: { $0.microphone < $1.microphone }) {
            hash.update(data: Data(profile.microphone.utf8) + [0])
            profile.voice.withUnsafeBytes { hash.update(bufferPointer: $0) }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension Voice {
    /// What came of talking to a locked Mac, never the words: nothing on the screen says so. Read it in Console.
    static let unlockLog = Logger(subsystem: "local.aurafall.app", category: "unlock")

    /// All that a locked Mac does for a voice. `said` is the sound of `request`.
    func unlock(_ request: String, _ said: [Float]) async {
        let session = Session.shared, stopsBefore = session.stops, spoken = Date(), isSure = await session.unlocker.mayUnlock(said)
        guard !Task.isCancelled, session.stops == stopsBefore else { return }
        Self.unlockLog.notice("Sure it was the owner: \(isSure, privacy: .public)")
        TimingLog.shared.spoke(until: spoken)
        session.submit(isSure ? request : "unlock my Mac", byOwner: isSure)   // from anyone else not even what else they want is done
    }

    /// The bar was still listening when the Mac was locked. Whoever comes by next may not be the owner.
    func screenWasLocked() { if Session.shared.micOn { stop() } }
}
