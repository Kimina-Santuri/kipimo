import Foundation

/// Direct form I biquad (double precision: loudness gating is sensitive to low-frequency filter error).
struct Biquad {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

    init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    @inline(__always) mutating func process(_ x: Double) -> Double {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x; y2 = y1; y1 = y
        return y
    }

    mutating func reset() { x1 = 0; x2 = 0; y1 = 0; y2 = 0 }

    /// BS.1770 stage 1: the head's high shelf (about +4 dB above 2 kHz), for any sample rate.
    static func kShelf(sampleRate fs: Double) -> Biquad {
        let f0 = 1681.974450955533, g = 3.999843853973347, q = 0.7071752369554196
        let k = tan(.pi * f0 / fs)
        let vh = pow(10, g / 20), vb = pow(vh, 0.4996667741545416)
        let a0 = 1 + k / q + k * k
        return Biquad(b0: (vh + vb * k / q + k * k) / a0,
                      b1: 2 * (k * k - vh) / a0,
                      b2: (vh - vb * k / q + k * k) / a0,
                      a1: 2 * (k * k - 1) / a0,
                      a2: (1 - k / q + k * k) / a0)
    }

    /// BS.1770 stage 2: the RLB high-pass (about 38 Hz).
    static func kHighPass(sampleRate fs: Double) -> Biquad {
        let f0 = 38.13547087602444, q = 0.5003270373238773
        let k = tan(.pi * f0 / fs)
        let a0 = 1 + k / q + k * k
        return Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
    }

    /// Butterworth low- or high-pass (Q = 0.7071); two in a row make a Linkwitz-Riley crossover.
    static func butterworth(lowPass: Bool, freq: Double, sampleRate fs: Double) -> Biquad {
        let w = 2 * .pi * freq / fs, cosw = cos(w), alpha = sin(w) / (2 * 0.7071067811865476)
        let a0 = 1 + alpha
        if lowPass {
            return Biquad(b0: (1 - cosw) / 2 / a0, b1: (1 - cosw) / a0, b2: (1 - cosw) / 2 / a0,
                          a1: -2 * cosw / a0, a2: (1 - alpha) / a0)
        }
        return Biquad(b0: (1 + cosw) / 2 / a0, b1: -(1 + cosw) / a0, b2: (1 + cosw) / 2 / a0,
                      a1: -2 * cosw / a0, a2: (1 - alpha) / a0)
    }
}

/// A chain of biquads (for the Linkwitz-Riley band splits).
struct FilterChain {
    var stages: [Biquad]
    @inline(__always) mutating func process(_ x: Double) -> Double {
        var v = x
        for i in stages.indices { v = stages[i].process(v) }
        return v
    }
}

@inline(__always) public func dB(_ x: Double) -> Double { x > 0 ? 20 * log10(x) : -.infinity }
@inline(__always) func powerDB(_ x: Double) -> Double { x > 0 ? 10 * log10(x) : -.infinity }
