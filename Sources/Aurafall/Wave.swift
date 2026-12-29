import AVFoundation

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

    static func encode(_ samples: [Float], rate: Int) -> Data { file(bytes(samples), rate: rate) }

    /// 16-bit mono samples without a header.
    static func bytes(_ samples: [Float]) -> Data { samples.map { Int16(max(-1, min(1, $0)) * 32767).littleEndian }.withUnsafeBytes { Data($0) } }

    static func file(_ sound: Data, rate: Int) -> Data {
        func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let size = UInt32(sound.count)
        var file = Data("RIFF".utf8) + little(36 + size) + Data("WAVEfmt ".utf8) + little(UInt32(16)) + little(UInt16(1)) + little(UInt16(1))
        file += little(UInt32(rate)) + little(UInt32(rate * 2)) + little(UInt16(2)) + little(UInt16(16)) + Data("data".utf8) + little(size)
        return file + sound
    }

    // MARK: Small enough for a slow relay

    /// The samples of an AAC recording (ADTS) of up to a minute; nil for anything else.
    static func decodeAAC(_ data: Data) async -> [Float]? {
        guard data.count > 7, data[data.startIndex] == 0xFF, data[data.startIndex + 1] & 0xF0 == 0xF0 else { return nil }
        return await Task.detached(priority: .userInitiated) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).aac")
            defer { try? FileManager.default.removeItem(at: url) }
            // Stricter, and nothing a phone says could be read while the Mac is locked, not even to unlock it.
            guard (try? data.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)) != nil, let file = try? AVAudioFile(forReading: url),
                  file.length > 0, Double(file.length) / file.processingFormat.sampleRate <= Double(maxSeconds) + 1,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)), (try? file.read(into: buffer)) != nil else { return nil }
            return Dictation.resample(buffer)
        }.value
    }

    /// 16-bit samples in a quarter of the space (IMA ADPCM): the first one, a step, whether the last half byte counts, then 4 bits for each of the others.
    /// Every piece can be read by itself, so a phone can go on after a break. `step` is carried from one to the next.
    static func pack(_ sound: Data, step: inout Int) -> Data {
        let samples = stride(from: sound.startIndex, to: sound.endIndex - 1, by: 2).map { Int(Int16(truncatingIfNeeded: Int(sound[$0]) | Int(sound[$0 + 1]) << 8)) }
        guard var last = samples.first else { return Data() }
        var out = Data([UInt8(last & 0xFF), UInt8(last >> 8 & 0xFF), UInt8(step), samples.count % 2 == 0 ? 1 : 0]), low: Int?
        for sample in samples.dropFirst() {
            let size = steps[step]
            var left = abs(sample - last), code = sample < last ? 8 : 0
            if left >= size { code |= 4; left -= size }
            if left >= size / 2 { code |= 2; left -= size / 2 }
            if left >= size / 4 { code |= 1 }
            next(code, &last, &step)
            if let first = low { out.append(UInt8(first | code << 4)); low = nil } else { low = code }
        }
        if let low { out.append(UInt8(low)) }
        return out
    }

    static func unpack(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[2] < steps.count else { return Data() }
        var last = Int(Int16(truncatingIfNeeded: Int(bytes[0]) | Int(bytes[1]) << 8)), step = Int(bytes[2]), samples = [last]
        for byte in bytes[4...] { for code in [Int(byte & 15), Int(byte >> 4)] { next(code, &last, &step); samples.append(last) } }
        if bytes[3] == 1 { samples.removeLast() }
        return samples.map { Int16($0).littleEndian }.withUnsafeBytes { Data($0) }
    }

    private static func next(_ code: Int, _ last: inout Int, _ step: inout Int) {
        let size = steps[step], change = size / 8 + (code & 4 != 0 ? size : 0) + (code & 2 != 0 ? size / 2 : 0) + (code & 1 != 0 ? size / 4 : 0)
        last = min(max(last + (code & 8 != 0 ? -change : change), -32768), 32767)
        step = min(max(step + [-1, -1, -1, -1, 2, 4, 6, 8][code & 7], 0), steps.count - 1)
    }
    private static let steps = [7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
                                337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894,
                                6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767]
}
