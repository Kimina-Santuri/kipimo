import Foundation

/// True peak (BS.1770-4 annex 2): the signal oversampled 8× up to 48 kHz (4× up to 96 kHz, 2× above)
/// with a polyphase Kaiser-windowed sinc, peak of the absolute value. 24 taps per phase (the annex
/// example uses 4× and 12). At 8× the reading is within about 0.1 dB of the real inter-sample peak.
struct TruePeakMeter {
    let factor: Int
    private let taps = 24
    private var coeffs: [Double]          // phase-major: coeffs[p * taps + k]
    private var hist: [Double]            // per channel 2·taps, each sample written twice so reads never wrap
    private var pos = 0

    init(sampleRate: Double) {
        factor = sampleRate <= 48_000 ? 8 : (sampleRate <= 96_000 ? 4 : 2)
        let n = factor * taps
        // Centred on a whole input sample, so phase 0 passes the original samples and the grid lands on them.
        let center = Double(n / 2)
        let beta = 6.0
        var h = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let t = (Double(i) - center) / Double(factor)
            let sinc = t == 0 ? 1 : sin(.pi * t) / (.pi * t)
            let x = (Double(i) - center) / center
            h[i] = sinc * TruePeakMeter.besselI0(beta * sqrt(max(0, 1 - x * x))) / TruePeakMeter.besselI0(beta)
        }
        var c = [Double](repeating: 0, count: n)
        for p in 0..<factor {
            var sum = 0.0
            for k in 0..<taps { sum += h[k * factor + p] }
            for k in 0..<taps { c[p * taps + k] = sum != 0 ? h[k * factor + p] / sum : 0 } // unity gain at DC per phase
        }
        coeffs = c
        hist = [Double](repeating: 0, count: 4 * taps)
    }

    private static func besselI0(_ x: Double) -> Double {
        var sum = 1.0, term = 1.0, k = 1.0
        while term > 1e-12 * sum {
            term *= (x / (2 * k)) * (x / (2 * k))
            sum += term
            k += 1
        }
        return sum
    }

    /// Feeds one stereo sample; returns the largest absolute oversampled value per channel.
    @inline(__always) mutating func process(left: Double, right: Double) -> (Double, Double) {
        let taps = self.taps, factor = self.factor
        pos = pos == 0 ? taps - 1 : pos - 1
        let p = pos
        return coeffs.withUnsafeBufferPointer { c in
            hist.withUnsafeMutableBufferPointer { h in
                // Left in h[0 ..< 2·taps], right in h[2·taps ..< 4·taps]; newest at index p (and p + taps).
                h[p] = left; h[p + taps] = left
                h[2 * taps + p] = right; h[3 * taps + p] = right
                let l = h.baseAddress! + p, r = h.baseAddress! + 2 * taps + p
                var pl = 0.0, pr = 0.0
                for ph in 0..<factor {
                    let cp = c.baseAddress! + ph * taps
                    var yl = 0.0, yr = 0.0
                    for k in 0..<taps { yl += cp[k] * l[k]; yr += cp[k] * r[k] }
                    pl = max(pl, abs(yl)); pr = max(pr, abs(yr))
                }
                return (pl, pr)
            }
        }
    }

    /// Includes the delayed interpolation response at EOF, without feeding other meters silence.
    mutating func finish() -> (Double, Double) {
        var peak = (0.0, 0.0)
        for _ in 0..<taps {
            let p = process(left: 0, right: 0)
            peak = (max(peak.0, p.0), max(peak.1, p.1))
        }
        return peak
    }

    mutating func reset() {
        hist = [Double](repeating: 0, count: 4 * taps)
        pos = 0
    }
}
