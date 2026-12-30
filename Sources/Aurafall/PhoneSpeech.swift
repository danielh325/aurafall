import Foundation

/// A reply as sound for a phone, which can have the beginning while the rest is still being made.
@MainActor
final class PhoneSpeech {
    /// Turns a text into sound, handing over each part as soon as it is ready.
    typealias Reader = (String, _ part: ([Float]) -> Void) async throws -> Void
    nonisolated static let rate = 24_000
    /// A phone starts to play once it has a little, so nothing longer is sent in one piece. Bytes.
    private static let piece = rate / 2

    let id = UUID().uuidString, phone: UUID, script: Script
    private var sound = Data(), isOver = false, hasFailed = false
    /// Where in the sound each sentence begins, for a phone that shows them.
    private var says: [(at: Int, text: String)] = []
    /// What the phone has to read with its own voice, as nothing could be made of it here.
    private var unread = ""
    private var work: Task<Void, Never>?, waiting: [CheckedContinuation<Void, Never>] = []

    init(_ script: Script, for phone: UUID, reader: @escaping Reader) {
        (self.phone, self.script) = (phone, script)
        work = Task {
            var count = 0
            while let text = await script.part(count) {
                count += 1
                if hasFailed { unread += " " + text; continue }
                let before = sound.count
                var sentences = SentenceTimes(text, speed: AppSettings.shared.speechSpeed)
                do {
                    try await reader(text) { part in
                        self.says += sentences.next(Double(part.count) / Double(Self.rate)).map { (self.sound.count + 2 * Int($0.at * Double(Self.rate)), $0.text) }
                        self.sound += Wave.bytes(part)
                        self.script.soundBegins()
                        self.wake()
                    }
                } catch {
                    if !Task.isCancelled { NSLog("Aurafall phone: no speech, so the phone reads the reply itself: \(error)") }
                    (hasFailed, unread) = (true, sound.count > before ? "" : text)
                }
            }
            unread = unread.trimmingCharacters(in: .whitespaces)
            isOver = true
            wake()
        }
    }

    func cancel() {
        work?.cancel()
        script.end()
    }

    private func wake() {
        waiting.forEach { $0.resume() }
        waiting = []
    }

    /// All of it as a file, or nil if that didn't work.
    func whole() async -> Data? {
        await work?.value
        return hasFailed ? nil : Wave.file(sound, rate: Self.rate)
    }

    /// The next piece for a phone that has so many bytes of sound already; `packed`, they come in a quarter of the space. The last one says what it has to read itself, mostly nothing; after that it is nil.
    /// With `telling`, each sentence's words come just before its sound.
    func pieces(from start: Int, packed: Bool = false, telling: Bool = false) -> () async -> Data? {
        var at = start, isLast = false, step = 0, told = -1
        func piece(_ kind: UInt8, _ body: Data) -> Data { Data([kind]) + withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + body }
        return { [self] in
            while at >= sound.count, !isOver { await withCheckedContinuation { waiting.append($0) } }
            guard !isLast else { return nil }
            isLast = at >= sound.count
            if telling, !isLast, let now = says.lastIndex(where: { $0.at <= at }), now > told {
                told = now
                return piece(3, Data(says[now].text.utf8))
            }
            let until = telling ? says.first { $0.at > at }?.at ?? .max : .max
            var next = isLast ? Data(unread.utf8) : Data(sound[at..<min(sound.count, at + Self.piece, until)])
            at += next.count
            if packed, !isLast { next = Wave.pack(next, step: &step) }
            return piece(isLast ? 0 : packed ? 2 : 1, next)
        }
    }
}
