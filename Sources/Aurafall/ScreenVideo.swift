import Foundation

/// The live screen as video, for one phone. Only what has changed is sent, and never more than the phone has confirmed there is room for.
///
/// To the phone, each time one byte that says what follows:
/// - 1, a picture: size (4 bytes), number (4), width (2), height (2), the last measured delay in ms (2), 1 if the screen has changed (1), then HEVC with start codes.
/// - 2, nothing new for a while.
/// - 3, only to a phone that asks for it: the number of a scroll (4) and of the picture (4) that is the first to show it, and comes next.
/// - 0, the end: size (4), then why, as text.
/// From the phone: 1 and the number (4) when a picture has arrived, 2 and the number when it can be seen there.
actor ScreenVideo {
    private let source: any VideoSource
    private let noPicture: String   // in the phone's language
    private let marks: ScrollMarks?
    private let send: @Sendable (Data) async -> Void, receive: @Sendable () async -> Data?
    private var encoder: ScreenEncoder?, size = (width: 0, height: 0)
    private var pace = VideoPace()
    private var taken: [UInt32: ContinuousClock.Instant] = [:]   // when the pictures on the way were taken
    private var number: UInt32 = 0
    private var lastArrived = 0.0
    private var delay = 0
    private let began = ContinuousClock.now
    private let (ticks, tick) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private var isOver = false, why: String?
    /// A picture made in a hurry is blurry. If nothing newer comes, it is sent again a few times, and each time only adds what was missing.
    private static let polish = 8, pause = 0.15
    /// Some phones' decoders hold a few pictures back until more come in. A picture that has arrived but isn't shown after this long is pushed out with a tiny one.
    private static let push = 6, patience = 0.04
    private static let signOfLife = 10.0

    init(_ source: any VideoSource, noPicture: String, marks: ScrollMarks? = nil, send: @escaping @Sendable (Data) async -> Void, receive: @escaping @Sendable () async -> Data?) {
        (self.source, self.noPicture, self.marks, self.send, self.receive) = (source, noPicture, marks, send, receive)
    }

    /// Until the phone hangs up or `mayGoOn`, asked every second, gives a reason to end.
    func run(_ mayGoOn: @escaping @Sendable () async -> String?) async {
        let listening = Task { await listen() }
        var watching: Task<Void, Never>?, problem: Error?
        do {
            try await source.start { [tick] in tick.yield() }
            watching = Task { await watch(mayGoOn) }   // not before, as it looks after the recording too and would start a second one
            try await sendAll()
        } catch { problem = error }
        listening.cancel()
        watching?.cancel()
        await source.stop()
        if let problem { NSLog("Aurafall phone: the live picture failed: \(problem)") }
        guard let why = why ?? problem.map({ _ in noPicture }) else { return }
        let text = Data(why.utf8)
        await send(Data([0]) + Self.bytes(UInt32(text.count)) + text)
    }

    private var now: Double { (ContinuousClock.now - began) / .seconds(1) }

    private func sendAll() async throws {
        var last = 0, again = 0, pushed = 0, lastSent = 0.0
        for await _ in ticks {
            if isOver || why != nil { return }
            if now - max(lastSent, 0) > Self.signOfLife {
                await send(Data([2]))
                lastSent = now
            }
            guard pace.mayGo, var picture = source.newest else { continue }
            let isNew = picture.number != last
            var look = ScreenEncoder.Look.normal
            if isNew { (again, pushed) = (0, 0) } else if pushed < Self.push, !taken.isEmpty, pace.isQuiet, now - max(lastSent, lastArrived) >= Self.patience { pushed += 1 } else if again < Self.polish, pace.isQuiet, now - lastSent >= Self.pause {
                again += 1
                look = .sharp
            } else { continue }
            if encoder == nil || size != picture.size {   // another display; begins with a whole picture
                let new = picture.size
                size = new
                // Starting one can take seconds and would hold up `watch`, so the phone would count as gone.
                encoder = try await Task.detached(priority: .userInitiated) { try ScreenEncoder(width: new.width, height: new.height) }.value
                // The desktop may have changed while VideoToolbox started.
                guard !isOver, why == nil, !Task.isCancelled else { return }
                guard let current = source.newest, current.size == new else { continue }
                picture = current
                last = 0
            }
            guard let encoder else { return }
            // Suddenly something else on the whole screen, over a slow link: first roughly, the polish makes it sharp.
            if isNew, pace.speed < 2_000_000, last == 0 || picture.changed > 0.3 && now - lastSent > 0.4 { look = .rough }
            encoder.aim(bits: pace.bits, fps: pace.fps, look)
            guard let frame = try await encoder.encode(picture.pixels) else {   // left out, because the last ones were expensive
                wake(in: 0.05)
                continue
            }
            last = picture.number
            number += 1
            if isNew { taken[number] = picture.taken }
            var head = Data([1]) + Self.bytes(UInt32(frame.data.count)) + Self.bytes(number)
            for value in [size.width, size.height, min(delay, 65_535)] { head += Self.bytes(UInt16(value)) }
            head.append(isNew ? 1 : 0)
            pace.sent(number, bytes: frame.data.count, at: now)
            if isNew, let scroll = marks?.shown(by: picture.moved) { head = Data([3]) + Self.bytes(scroll) + Self.bytes(number) + head }
            await send(head + frame.data)
            if look == .sharp, frame.data.count < 400 { again = Self.polish }   // nothing was missing any more
            lastSent = now
            wake(in: Self.pause)
        }
    }

    private static func bytes(_ value: some FixedWidthInteger) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }

    private func wake(in seconds: Double) {
        Task { [tick] in
            try? await Task.sleep(for: .seconds(seconds))
            tick.yield()
        }
    }

    private func watch(_ mayGoOn: @Sendable () async -> String?) async {
        while !Task.isCancelled {
            why = await mayGoOn()
            if why == nil {
                do { try await source.check() } catch {
                    NSLog("Aurafall phone: no live picture: \(error)")
                    why = noPicture
                }
            }
            tick.yield()
            if why != nil { return }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func listen() async {
        var waiting = Data()
        while let more = await receive() {
            waiting += more
            while waiting.count >= 5 {
                let answer = waiting.prefix(5), number = answer.dropFirst().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                waiting = Data(waiting.dropFirst(5))
                if answer.first == 1 {
                    pace.arrived(number, at: now)
                    lastArrived = now
                    wake(in: Self.patience)
                } else if let start = taken.removeValue(forKey: number) { delay = Int((ContinuousClock.now - start) / .milliseconds(1)) }
            }
            tick.yield()
        }
        isOver = true
        tick.yield()
    }
}
