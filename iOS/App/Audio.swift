import Foundation

nonisolated let sampleRate = 16_000

/// Puts a WAV header in front of 16-bit mono samples.
nonisolated func wav(_ samples: [Int16]) -> Data {
    let bytes = samples.count * 2
    var file = Data("RIFF".utf8)
    func add<T: FixedWidthInteger>(_ number: T) { withUnsafeBytes(of: number.littleEndian) { file.append(contentsOf: $0) } }
    add(UInt32(36 + bytes))
    file.append(Data("WAVEfmt ".utf8))
    add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(sampleRate)); add(UInt32(sampleRate * 2)); add(UInt16(2)); add(UInt16(16))
    file.append(Data("data".utf8))
    add(UInt32(bytes))
    samples.withUnsafeBytes { file.append(contentsOf: $0) }
    return file
}

nonisolated func loudness(_ samples: some Collection<Int16>) -> Double {
    samples.isEmpty ? 0 : (samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
}

/// Tells from loudness alone when someone has finished talking: well above the background, then quiet again.
nonisolated struct EndOfSpeech {
    enum Verdict { case listening, finished, nothing }

    static let frame = 30
    static let longest = 60_000   // the Mac takes no longer recordings
    static let pause = 1_300
    static let nothing = 7_000
    private static let shortestSpeech = 150
    private static let warmUp = 150
    private static let aboveBackground = 2.5
    private static let quietestSpeech = 50.0

    private var background = 0.0
    private var total = 0
    private var speech = 0
    private var quiet = 0
    var isFull: Bool { total >= Self.longest }

    /// Takes the loudness of the next `frame` milliseconds.
    mutating func hear(_ loudness: Double) -> Verdict {
        total += Self.frame
        if total <= Self.warmUp { return .listening }   // microphones start with silence or a click
        // Follows the background down quickly and up slowly, so talking doesn't count as background but a passing bus soon does.
        let follows = background == 0 ? loudness : loudness < background ? background * 0.7 + loudness * 0.3 : background * 1.008
        background = max(follows, Self.quietestSpeech / Self.aboveBackground)
        if loudness > background * Self.aboveBackground {
            speech += Self.frame
            quiet = 0
        } else { quiet += Self.frame }
        let hasSpoken = speech >= Self.shortestSpeech
        if isFull { return hasSpoken ? .finished : .nothing }
        if hasSpoken { return quiet >= Self.pause ? .finished : .listening }
        return total >= Self.nothing ? .nothing : .listening
    }
}

/// Two short notes with soft edges.
nonisolated func tone(_ first: Double, _ second: Double) -> [Int16] {
    let note = sampleRate * 90 / 1000
    return (0 ..< note * 2).map { i in
        let at = Double(i % note), t = at / Double(note)
        return Int16(sin(2 * .pi * (i < note ? first : second) * at / Double(sampleRate)) * sin(.pi * t) * (1 - t * 0.4) * 6_000)
    }
}
