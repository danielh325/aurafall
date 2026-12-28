import Foundation

/// Decides when the next picture may go and how big it may be, from how fast the phone confirms the earlier ones.
/// Pictures wait here, where they can still be replaced by a newer one, and never in the network, where they would only get old.
struct VideoPace {
    private struct Sent { let bytes: Int, at: Double, arrivedBefore: Int, wasFull: Bool }
    private var sent: [UInt32: Sent] = [:]
    private var arrived = 0
    private var underway = 0
    /// Bits per second the link seems to carry. Starts low, because too much at once can't be taken back.
    private(set) var speed = 400_000.0
    static let slowest = 100_000.0, fastest = 8_000_000.0
    /// How much time's worth of pictures may be on the way.
    static let ahead = 0.25

    private var limit: Int { max(3_000, Int(speed * Self.ahead / 8)) }
    var mayGo: Bool { underway < limit && sent.count < 6 }
    var isQuiet: Bool { sent.isEmpty }
    /// More pictures if the link carries them; on a slow one fewer, so that each stays readable.
    var fps: Double { min(max(speed / 60_000, 5), 20) }
    var bits: Double { speed * 0.8 }

    mutating func sent(_ number: UInt32, bytes: Int, at now: Double) {
        underway += bytes
        sent[number] = Sent(bytes: bytes, at: now, arrivedBefore: arrived, wasFull: underway >= limit)
    }

    mutating func arrived(_ number: UInt32, at now: Double) {
        guard let one = sent.removeValue(forKey: number) else { return }
        underway -= one.bytes
        arrived += one.bytes
        let seen = Double(arrived - one.arrivedBefore) * 8 / max(now - one.at, 0.001)
        // A link that wasn't kept busy only shows what it can carry at least.
        if one.wasFull { speed = seen > speed ? min(seen, speed * 1.25) : speed * 0.7 + seen * 0.3 } else if seen > speed { speed = min(seen, speed * 1.1) }
        speed = min(max(speed, Self.slowest), Self.fastest)
    }
}
