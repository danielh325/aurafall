import Foundation

/// WAV files, as the phone sends its recordings and gets its spoken replies.
enum Wave {
    static let maxSeconds = 60
    static let maxBytes = maxSeconds * Int(Dictation.sampleRate) * 2 + 4096   // and room for the headers

    /// The samples of a 16 kHz mono 16-bit recording; nil for anything else, since the file comes from outside.
    static func decode(_ file: Data) -> [Float]? {
        let bytes = [UInt8](file)
        func number(_ at: Int, _ size: Int) -> Int { (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
        func isName(_ name: String, _ at: Int) -> Bool { bytes[at..<at + 4].elementsEqual(name.utf8) }
        guard bytes.count >= 12, isName("RIFF", 0), isName("WAVE", 8) else { return nil }
        var at = 12, isRightKind = false
        while at + 8 <= bytes.count {
            let size = number(at + 4, 4), start = at + 8
            guard size <= bytes.count - start else { return nil }
            if isName("fmt ", at) {
                guard size >= 16, number(start, 2) == 1, number(start + 2, 2) == 1, number(start + 4, 4) == Int(Dictation.sampleRate), number(start + 14, 2) == 16 else { return nil }
                isRightKind = true
            } else if isName("data", at) {
                guard isRightKind, size % 2 == 0, size <= maxSeconds * Int(Dictation.sampleRate) * 2 else { return nil }
                return stride(from: start, to: start + size, by: 2).map { Float(Int16(truncatingIfNeeded: number($0, 2))) / 32768 }
            }
            at = start + size + size % 2
        }
        return nil
    }

    static func encode(_ samples: [Float], rate: Int) -> Data {
        func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let size = UInt32(samples.count * 2)
        var file = Data("RIFF".utf8) + little(36 + size) + Data("WAVEfmt ".utf8) + little(UInt32(16)) + little(UInt16(1)) + little(UInt16(1))
        file += little(UInt32(rate)) + little(UInt32(rate * 2)) + little(UInt16(2)) + little(UInt16(16)) + Data("data".utf8) + little(size)
        return file + samples.map { Int16(max(-1, min(1, $0)) * 32767).littleEndian }.withUnsafeBytes { Data($0) }
    }
}
