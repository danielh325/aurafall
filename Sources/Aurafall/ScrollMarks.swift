import Foundation

/// The scrolls a phone has asked for while it watches the screen, by its own numbers, so that it can be told which picture is the first to show each. The phone measures with that
/// how long a tap takes to be seen.
final class ScrollMarks: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [(id: UInt32, at: ContinuousClock.Instant)] = []
    /// What changes later than this has another reason: the page was at its end already.
    private static let patience = Duration.seconds(1)

    func add(_ id: UInt32, at: ContinuousClock.Instant = .now) { lock.withLock { waiting = waiting.suffix(20) + [(id, at)] } }

    /// The newest scroll that is the reason for a change at `moved`. It counts only once, and so do those before it.
    func shown(by moved: ContinuousClock.Instant?) -> UInt32? {
        guard let moved else { return nil }
        return lock.withLock {
            let done = waiting.filter { $0.at < moved }
            waiting.removeAll { $0.at < moved }
            return done.last.flatMap { moved - $0.at < Self.patience ? $0.id : nil }
        }
    }
}
