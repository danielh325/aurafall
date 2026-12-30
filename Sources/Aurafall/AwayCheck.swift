import AppKit

/// "Try it": the user closes the lid for half a minute, and this says in plain words what the Mac really did.
@MainActor
final class AwayCheck: ObservableObject {
    static let shared = AwayCheck(.shared)

    enum Step: Equatable { case ready, closeLid, closed, done([Line]), failed(String) }
    struct Line: Equatable { let good: Bool, text: String }

    /// What a screenshot was like. The picture itself is thrown away.
    struct Look: Equatable {
        let size: CGSize, isBlank: Bool

        init(size: CGSize, isBlank: Bool) { (self.size, self.isBlank) = (size, isBlank) }

        init(_ image: CGImage) {
            let side = 64
            var pixels = [UInt8](repeating: 0, count: side * side)
            let drawn = pixels.withUnsafeMutableBytes { bytes in
                CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
                    .map { $0.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side)) } != nil
            }
            self.init(size: CGSize(width: image.width, height: image.height), isBlank: !drawn || pixels.allSatisfy { $0 < 12 })
        }
    }

    enum Screen { case builtIn, standIn, none }
    struct Findings {
        var closedFor: TimeInterval = 0, slept: TimeInterval = 0
        var before: Look?, during: (look: Look, screen: Screen)?
        /// From opening the lid until macOS said the Mac was locked.
        var lockedAfter: TimeInterval?
        var ending: Away.Reason?
    }

    /// How long the lid has to be closed for a useful answer, and how long to wait for the user to close it, then to open it.
    static let shortest: TimeInterval = 20, patience: TimeInterval = 120
    private static let lockPatience: TimeInterval = 30, pause = Duration.milliseconds(250)
    /// Displays need a few seconds to settle after the lid closes.
    private static let lookAfter: TimeInterval = 10

    @Published private(set) var step = Step.ready
    private let away: Away
    private let look: () async throws -> Look
    private let sleptSoFar: () -> TimeInterval
    private let now: () -> Date
    private let wait: (Duration) async -> Void

    init(_ away: Away, look: @escaping () async throws -> Look = AwayCheck.lookNow, sleptSoFar: @escaping () -> TimeInterval = AwayCheck.sleptSinceStart,
         now: @escaping () -> Date = { Date() }, wait: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        (self.away, self.look, self.sleptSoFar, self.now, self.wait) = (away, look, sleptSoFar, now, wait)
    }

    var isRunning: Bool { step == .closeLid || step == .closed }

    func run() async {
        guard !isRunning else { return }
        guard away.phase == .off else { step = .failed("Turn off Stay awake first."); return }
        step = .closeLid
        var found = Findings()
        found.before = try? await look()
        // No black screen: the user still has to read what to do.
        do { try away.start(.init(minutes: 60, withLidClosed: true)) } catch {
            step = .failed((error as? ToolError)?.message ?? error.localizedDescription)
            return
        }
        var closedAt = now(), sleptBefore = sleptSoFar()
        await wait(upTo: Self.patience) {
            if !self.away.isOn || (self.away.phase == .gone && self.away.lidClosed) { return true }
            (closedAt, sleptBefore) = (self.now(), self.sleptSoFar())   // a Mac that sleeps as the lid closes never gets to a later moment
            return false
        }
        guard away.lidClosed, away.phase != .here else {
            let why = away.ended?.why.text
            away.end()
            step = .failed(why.map { "It ended early: \($0)." } ?? "The lid wasn't closed, so there is nothing to report.")
            return
        }
        step = .closed
        await wait(upTo: Self.lookAfter) { self.away.phase != .gone }
        if away.phase == .gone {
            let look = (try? await look()) ?? Look(size: .zero, isBlank: true)
            found.during = (look, !away.hasScreen ? .none : away.usesStandIn ? .standIn : .builtIn)
        }
        await wait(upTo: Self.patience) { self.away.phase != .gone && self.away.isLidOpen }
        found.slept = sleptSoFar() - sleptBefore   // before it may sleep on purpose
        found.closedFor = now().timeIntervalSince(closedAt)
        away.end()   // nobody opened the lid, so don't keep the Mac awake for a test
        await wait(upTo: Self.lockPatience) { self.away.phase == .off }
        if let ended = away.ended {
            let asleep = ended.why == .slept ? found.slept : 0   // it was told to lock before that
            found.lockedAfter = ended.locked ? max(0, ended.at.timeIntervalSince(ended.noticed) - asleep) : nil
            found.ending = ended.why
        }
        step = .done(Self.report(found))
    }

    private func wait(upTo limit: TimeInterval, until isDone: () -> Bool) async {
        let deadline = now().addingTimeInterval(limit)
        while !isDone(), now() < deadline, !Task.isCancelled { await wait(Self.pause) }
    }

    static func report(_ f: Findings) -> [Line] {
        func seconds(_ t: TimeInterval) -> String { t < 10 ? tr("\(String(format: "%.1f", t)) seconds") : tr("\(String(Int(t.rounded()))) seconds") }
        guard f.closedFor >= shortest else {
            return [Line(good: false, text: tr("The lid was only closed for \(seconds(f.closedFor)). Try again and leave it closed for 30."))] + [lock(f, seconds)]
        }
        let awake = f.slept < 1
            ? Line(good: true, text: tr("Your Mac stayed awake for all \(seconds(f.closedFor)) with the lid closed."))
            : Line(good: false, text: tr("Your Mac slept for \(seconds(f.slept)) of the \(seconds(f.closedFor)), so \(AppName.current) couldn't work then."))
        guard let during = f.during else { return [awake, Line(good: false, text: tr("It ended too soon to see whether screenshots work.")), lock(f, seconds)] }
        let screen = switch during.screen {
        case .builtIn: Line(good: true, text: tr("The built-in screen stayed available."))
        case .standIn: Line(good: true, text: tr("The built-in screen went away, and a stand-in screen took its place."))
        case .none: Line(good: false, text: tr("There was no screen with the lid closed, so \(AppName.current) can't click or see anything then."))
        }
        let seen = during.look.isBlank
            ? Line(good: false, text: tr("Screenshots came out empty, so \(AppName.current) can't see your apps with the lid closed."))
            : Line(good: true, text: f.before.map { $0.size == during.look.size } ?? true ? tr("Screenshots worked.") : tr("Screenshots worked, in a different size than with the lid open."))
        return [awake, screen, seen, lock(f, seconds)]
    }

    private static func lock(_ f: Findings, _ seconds: (TimeInterval) -> String) -> Line {
        guard let after = f.lockedAfter else { return Line(good: false, text: tr("Your Mac didn't lock. Don't keep it running with the lid closed.")) }
        let why = switch f.ending {
        case .opened: tr("you opened the lid")
        case .turnedOff, nil: tr("the test ended")
        case let ending?: tr("it noticed that \(Interface.text(ending.text))")
        }
        return Line(good: after < 5, text: tr("Your Mac was locked \(seconds(after)) after \(why)."))
    }

    // MARK: The real Mac

    private static func lookNow() async throws -> Look {
        guard let data = Data(base64Encoded: try await ScreenCapture.shared.capture().jpegBase64),
              let image = NSBitmapImageRep(data: data)?.cgImage else { throw ToolError.failed("No picture") }
        return Look(image)
    }

    /// One clock stops while the Mac sleeps, the other doesn't.
    private nonisolated static let clocks = (all: ContinuousClock.now, awake: SuspendingClock.now)
    nonisolated static func sleptSinceStart() -> TimeInterval {
        (clocks.all.duration(to: .now) - clocks.awake.duration(to: .now)) / .seconds(1)
    }
}
