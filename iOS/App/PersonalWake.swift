import Foundation

/// Local phrase matcher, never a speaker identity or an approval. Store only normalized
/// spectral shapes. Training and inference use the same 16 kHz mono input as LiveAudio.
nonisolated struct PersonalWake: Codable, Sendable {
    typealias Shape = [Float]
    let examples: [Shape]
    let limit: Float
    let farewellLimit: Float
    static let file = URL.cachesDirectory.appending(path: "wake-patterns.json")
    static let prompts = Array(repeating: ["Hey Jarvis", "Hi Jarvis"], count: 4).flatMap { $0 }
        + Array(repeating: ["Bye Jarvis", "Goodbye Jarvis"], count: 4).flatMap { $0 }
        + ["Hey there", "Hi James", "Good morning", "Open Safari"]

    static func load() -> Self? {
        guard let data = try? Data(contentsOf: file), let value = try? JSONDecoder().decode(Self.self, from: data),
              value.examples.count == 12, value.examples.allSatisfy({ $0.count == 240 }) else { return nil }
        return value
    }

    // A 20-frame contour of twelve frequency bands. Ignore the quiet leading and trailing frames.
    private static let filters: [[Float]] = (0..<12).map { band in
        let frequency = 200.0 * pow(1.33, Double(band))
        return [0.92, 1.0, 1.08].map { Float(2 * cos(2 * Double.pi * frequency * $0 / 16000)) }
    }

    static func shape(_ samples: [Int16]) -> Shape? {
        let frames = samples.count / 320
        guard frames >= 12, frames <= 300 else { return nil }
        let levels = (0..<frames).map { loudness(samples[($0 * 320)..<($0 * 320 + 320)]) }
        let floor = max(60, (levels.max() ?? 0) * 0.08)
        guard let first = levels.firstIndex(where: { $0 > floor }), let last = levels.lastIndex(where: { $0 > floor }),
              (11...100).contains(last - first) else { return nil }
        var result = Shape()
        for step in 0..<20 {
            let index = first + (last - first) * step / 19
            let frame = samples[(index * 320)..<(index * 320 + 320)]
            let values: [Float] = filters.map { band in
                var power: Float = 1
                for coefficient in band {
                    var a: Float = 0, b: Float = 0
                    for x in frame {
                        let next = Float(x) + coefficient * a - b
                        b = a
                        a = next
                    }
                    power += max(0, a*a + b*b - coefficient*a*b)
                }
                return log(power)
            }
            let mean = values.reduce(0,+) / 12
            let centered = values.map { $0 - mean }
            let norm = max(1, centered.reduce(Float.zero) { $0 + $1 * $1 }.squareRoot())
            result += centered.map { $0 / norm }
        }
        return result
    }

    private static func distance(_ shape: Shape, to examples: [Shape]) -> Float {
        // Two neighbors must agree. A single poorly recorded example cannot decide.
        examples.map { example in
            zip(shape, example).reduce(Float.zero) { sum, pair in
                let delta = pair.0 - pair.1
                return sum + delta * delta
            } / 20
        }.sorted()[1]
    }

    init?(_ lessons: [Shape]) {
        guard lessons.count == Self.prompts.count, lessons.allSatisfy({ $0.count == 240 }) else { return nil }
        let hello = Array(lessons.prefix(6)), bye = Array(lessons[8..<14])
        func threshold(_ training: [Shape], _ held: ArraySlice<Shape>) -> Float? {
            let positive = held.map { Self.distance($0, to: training) }.max()!
            let other = lessons.suffix(4).map { Self.distance($0, to: training) }.min()!
            guard positive + 0.025 < other else { return nil }
            return positive + min(0.05, (other - positive) / 3)
        }
        guard let hi = threshold(hello, lessons[6..<8]), let byeLimit = threshold(bye, lessons[14..<16]) else { return nil }
        guard lessons[6..<8].allSatisfy({ Self.distance($0, to: hello) < Self.distance($0, to: bye) }),
              lessons[14..<16].allSatisfy({ Self.distance($0, to: bye) < Self.distance($0, to: hello) }) else { return nil }
        examples = hello + bye
        limit = hi
        farewellLimit = byeLimit
    }

    func matches(_ samples: [Int16], goodbye: Bool = false) -> Bool {
        guard let shape = Self.shape(samples) else { return false }
        let hi = Self.distance(shape, to: Array(examples.prefix(6)))
        let bye = Self.distance(shape, to: Array(examples.suffix(6)))
        return goodbye ? bye < hi && bye <= farewellLimit : hi < bye && hi <= limit
    }
}
