import AppKit

/// Three clear notes rising when it begins to listen, two falling when it stops. Not on the main thread, which the first sound would hold up for 0.2 s.
actor Chime {
    static let shared = Chime()
    static let rising: [Float] = [784, 1047, 1568], falling: [Float] = [1047, 784]   // Hz; the speech detector takes lower ones for a voice
    static let length: Float = 0.6   // seconds
    private let start = NSSound(data: Wave.encode(samples(rising), rate: 44_100)), end = NSSound(data: Wave.encode(samples(falling), rate: 44_100))

    func play(isListening: Bool, volume: Float = 1) -> Bool {
        [start, end].forEach { $0?.stop() }
        let sound = isListening ? start : end
        sound?.volume = volume
        return sound?.play() == true
    }

    /// Short, because the microphone is on while it plays and the user may already be talking. Loud enough to hear with the Mac turned down.
    static func samples(_ notes: [Float], rate: Float = 44_100) -> [Float] {
        let gap: Float = 0.09
        return (0..<Int(length * rate)).map { i in
            notes.enumerated().reduce(0) { sum, note in
                let time = Float(i) / rate - Float(note.offset) * gap, turn = 2 * Float.pi * note.element * time
                return time < 0 ? sum : sum + 0.3 * min(1, time / 0.008) * exp(-14 * time) * (sin(turn) + 0.25 * sin(2 * turn))
            }
        }
    }
}
