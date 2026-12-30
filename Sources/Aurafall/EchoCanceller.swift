import Accelerate

/// Takes what Aurafall itself is saying out of what the microphone hears, so people can talk over it.
/// It keeps learning how sound gets from the speakers to the microphone: for each frequency, and for each 16 ms that it may be late
/// (a partitioned-block frequency-domain Kalman filter). Apple's own takes seconds to start and stops the microphone meanwhile.
nonisolated final class EchoCanceller {
    static let block = 256   // samples at 16 kHz
    private static let latest = 24   // blocks: sound that arrives up to 0.38 s late still counts as the echo
    private static let memory: Float = 0.9995   // how much of what it learned it trusts a block later
    private static let quiet: Float = 1e-6
    /// Measured with recordings of 36 laptops and phones that play speech: weaker damping leaves enough of it to be taken for a person.
    private static let damping: Float = 16, leftRise: Float = 1.005, least: Float = 0.03

    private let fft = vDSP.FFT(log2n: 9, radix: .radix2, ofType: DSPSplitComplex.self)!
    private var recent = [Float](repeating: 0, count: 2 * block)
    private var played = [Spectrum](repeating: Spectrum(), count: latest)   // the newest first
    private var path = [Spectrum](repeating: Spectrum(), count: latest)
    private var doubt = [[Float]](repeating: [Float](repeating: 1, count: block), count: latest)
    private var rest = [Float](repeating: 0, count: block)   // how loud each frequency is without the echo
    // What the filter can't take out (the speakers distort) is estimated from how much was left when only Aurafall spoke.
    private var left = [Float](repeating: 1, count: block), heardPower = [Float](repeating: 0, count: block), echoPower = [Float](repeating: 0, count: block)
    private var level: (heard: Float, left: Float) = (0, 0)
    private var before = [Float](repeating: 0, count: block), tail = [Float](repeating: 0, count: block)
    private static let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: 2 * block, isHalfWindow: false).map { $0.squareRoot() }

    /// A new recording: the last one is over, but the room is still the same.
    func begin() { (recent, played) = ([Float](repeating: 0, count: 2 * Self.block), [Spectrum](repeating: Spectrum(), count: Self.latest)) }

    /// One block of the microphone, and what was playing at that time. Also returns what is left after damping what still sounds like the echo:
    /// good for telling whether someone is talking, but it eats some of their words.
    func clean(_ microphone: ArraySlice<Float>, playing: ArraySlice<Float>) -> (sound: [Float], damped: [Float]) {
        recent = recent.suffix(Self.block) + playing
        played.removeLast()
        played.insert(spectrum(recent), at: 0)
        var echo = Spectrum()
        for (sound, way) in zip(played, path) { echo.add(sound.times(way)) }
        let cleaned = vDSP.subtract(Array(microphone), samples(echo).suffix(Self.block))
        learn(from: spectrum([Float](repeating: 0, count: Self.block) + cleaned))
        level = (0.9 * level.heard + 0.1 * vDSP.meanSquare(microphone), 0.9 * level.left + 0.1 * vDSP.meanSquare(cleaned))
        if level.left > level.heard { vDSP.fill(&left, with: 1) }   // the Mac was moved, or its volume changed: what it learned is wrong now
        return (cleaned, damp(cleaned, echo))
    }

    private func learn(from error: Spectrum) {
        rest = vDSP.add(multiplication: (rest, 0.8), multiplication: (error.power, 0.2))
        let powers = played.map(\.power)
        var total = vDSP.add(Self.quiet, vDSP.multiply(2, rest))
        for (power, doubt) in zip(powers, doubt) { total = vDSP.add(multiplication: (power, doubt), total) }
        for i in path.indices {
            let step = vDSP.divide(doubt[i], total)
            var change = samples(played[i].conjugateTimes(error).scaled(step))
            vDSP.fill(&change[Self.block...], with: 0)   // a block can't be later than its own length
            path[i].add(spectrum(change))
            path[i] = path[i].scaled([Float](repeating: Self.memory, count: Self.block))
            let sure = vDSP.subtract([Float](repeating: 1, count: Self.block), vDSP.multiply(0.5, vDSP.multiply(step, powers[i])))
            let kept = Self.memory * Self.memory
            doubt[i] = vDSP.add(multiplication: (vDSP.multiply(doubt[i], sure), kept), multiplication: (vDSP.add(Self.quiet, path[i].power), 1 - kept))
        }
    }

    private func damp(_ cleaned: [Float], _ echo: Spectrum) -> [Float] {
        var now = spectrum(vDSP.multiply(before + cleaned, Self.window))
        before = cleaned
        heardPower = vDSP.add(multiplication: (heardPower, 0.6), multiplication: (now.power, 0.4))
        echoPower = vDSP.add(multiplication: (echoPower, 0.6), multiplication: (echo.power, 0.4))
        for i in 0..<Self.block {
            let share = heardPower[i] / (echoPower[i] + Self.quiet)
            left[i] = share < left[i] ? 0.9 * left[i] + 0.1 * share : min(1, left[i] * Self.leftRise)
            let gain = max(Self.least, 1 - Self.damping * left[i] * echoPower[i] / (heardPower[i] + Self.quiet))
            now.re[i] *= gain; now.im[i] *= gain
        }
        let sound = vDSP.multiply(samples(now), Self.window)
        defer { tail = Array(sound.suffix(Self.block)) }
        return vDSP.add(sound.prefix(Self.block), tail)
    }

    // MARK: Frequencies

    nonisolated private struct Spectrum {   // without the lowest and the highest one, which hold no speech
        var re = [Float](repeating: 0, count: block), im = [Float](repeating: 0, count: block)
        var power: [Float] { vDSP.add(multiplication: (re, re), multiplication: (im, im)) }
        mutating func add(_ other: Spectrum) { (re, im) = (vDSP.add(re, other.re), vDSP.add(im, other.im)) }
        func scaled(_ by: [Float]) -> Spectrum { Spectrum(re: vDSP.multiply(re, by), im: vDSP.multiply(im, by)) }
        func times(_ o: Spectrum) -> Spectrum {
            Spectrum(re: vDSP.subtract(multiplication: (re, o.re), multiplication: (im, o.im)), im: vDSP.add(multiplication: (re, o.im), multiplication: (im, o.re)))
        }
        func conjugateTimes(_ o: Spectrum) -> Spectrum {
            Spectrum(re: vDSP.add(multiplication: (re, o.re), multiplication: (im, o.im)), im: vDSP.subtract(multiplication: (re, o.im), multiplication: (im, o.re)))
        }
    }

    private func spectrum(_ samples: [Float]) -> Spectrum {
        var input = Spectrum(), out = Spectrum()
        for i in 0..<Self.block { (input.re[i], input.im[i]) = (samples[2 * i] / 2, samples[2 * i + 1] / 2) }   // the FFT gives twice the value
        transform(&input, &out) { fft.forward(input: $0, output: &$1) }
        (out.re[0], out.im[0]) = (0, 0)
        return out
    }

    private func samples(_ spectrum: Spectrum) -> [Float] {
        var input = spectrum, out = Spectrum()
        transform(&input, &out) { fft.inverse(input: $0, output: &$1) }
        return (0..<2 * Self.block).map { ($0 % 2 == 0 ? out.re[$0 / 2] : out.im[$0 / 2]) / Float(2 * Self.block) }
    }

    private func transform(_ input: inout Spectrum, _ out: inout Spectrum, _ run: (DSPSplitComplex, inout DSPSplitComplex) -> Void) {
        input.re.withUnsafeMutableBufferPointer { a in input.im.withUnsafeMutableBufferPointer { b in
            out.re.withUnsafeMutableBufferPointer { c in out.im.withUnsafeMutableBufferPointer { d in
                var result = DSPSplitComplex(realp: c.baseAddress!, imagp: d.baseAddress!)
                run(DSPSplitComplex(realp: a.baseAddress!, imagp: b.baseAddress!), &result)
            } }
        } }
    }
}
