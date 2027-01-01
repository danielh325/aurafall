import Foundation

/// Only an already authorized hands-free session can be interrupted. A manual
/// stop or pairing change clears the entire pending restart, including retries.
nonisolated enum MicRecovery: Equatable {
    case idle, interrupted, ready, starting(Int)

    var pending: Bool { self != .idle }

    mutating func interrupt(listening: Bool) {
        self = listening || pending ? .interrupted : .idle
    }

    mutating func ended(allowed: Bool) {
        guard self == .interrupted else { return }
        self = allowed ? .ready : .idle
    }

    mutating func beginIfReady(busy: Bool) -> Bool {
        guard self == .ready, !busy else { return false }
        self = .starting(0)
        return true
    }

    /// Audio session activation can fail briefly while a call releases the device.
    mutating func retryDelay() -> Duration? {
        let delays = [250, 500, 1000, 2000]
        guard case .starting(let index) = self, delays.indices.contains(index) else { return nil }
        self = .starting(index + 1)
        return .milliseconds(delays[index])
    }
}

/// Changes in network reachability wake sleeping retries. When the event stream
/// itself is stale, replace just that stream. A command in flight keeps its ID.
nonisolated struct EventLink {
    private var lastSign: TimeInterval?
    private var attemptStarted: TimeInterval?
    private(set) var generation: UInt64 = 0
    private var nextDelay = 0.25

    mutating func reset() {
        generation &+= 1
        lastSign = nil
        attemptStarted = nil
        nextDelay = 0.25
    }

    mutating func beganAttempt(at now: TimeInterval) {
        attemptStarted = now
        lastSign = nil
    }

    mutating func received(at now: TimeInterval) {
        lastSign = now
        nextDelay = 0.25
    }

    func needsRefresh(at now: TimeInterval, silence: TimeInterval, returned: Bool) -> Bool {
        guard let reference = lastSign ?? attemptStarted else { return false }
        return returned || now - reference >= silence
    }

    mutating func retry(active: Bool) -> TimeInterval {
        let delay = min(nextDelay, active ? 2 : 30)
        nextDelay = min(delay * 2, 30)
        return delay
    }
}
