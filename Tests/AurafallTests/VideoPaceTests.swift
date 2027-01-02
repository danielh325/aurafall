import Testing
@testable import Aurafall

/// A link that carries so many bits a second, with a delay. Returns the pictures a second, how late they were on average, and the speed it settled on.
private func ride(_ bits: Double, delay: Double, seconds: Double = 20, wants: Double = 20) -> (fps: Double, late: Double, speed: Double) {
    var pace = VideoPace(), now = 0.0, free = 0.0, next = 0.0, number: UInt32 = 0, coming: [(at: Double, number: UInt32)] = [], late: [Double] = []
    while now < seconds {
        while let first = coming.first, first.at <= now { pace.arrived(first.number, at: now); coming.removeFirst() }
        if now >= next, pace.mayGo {
            number += 1
            let bytes = Int(pace.bits / pace.fps / 8)
            pace.sent(number, bytes: bytes, at: now)
            free = max(free, now) + Double(bytes * 8) / bits
            coming.append((free + delay, number))
            if now > seconds / 2 { late.append(free + delay / 2 - now) }
            next = now + 1 / wants
        }
        now += 0.002
    }
    return (Double(late.count) / (seconds / 2), late.reduce(0, +) / Double(max(1, late.count)), pace.speed)
}

@Test func theVideoFitsTheLink() {
    for (bits, delay) in [(400_000.0, 0.05), (400_000, 0.2), (2_000_000, 0.05), (20_000_000, 0.02), (150_000, 0.1)] {
        let (fps, late, speed) = ride(bits, delay: delay)
        print("Video simulation", bits, delay, fps, late)
        #expect(late < 0.30, "\(bits): \(late) s late")   // nothing piles up on the way
        #expect(fps > 3, "\(bits): \(fps) a second")
        #expect(speed < bits * 1.5 && speed > min(bits, 1_000_000) * 0.3, "\(bits): took it for \(speed)")
    }
}
