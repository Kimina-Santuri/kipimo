import Foundation

/// Phase correlation, width and balance for the whole signal and four bands
/// (lows < 150 Hz, mids 150 Hz–1.5 kHz, highs 1.5–7 kHz, air > 7 kHz; Linkwitz-Riley 4th order splits).
struct StereoMeter {
    static let bandNames = ["Low", "Mid", "High", "Air"]
    static let crossovers = [150.0, 1500.0, 7000.0]

    struct Averages {
        var lr = 0.0, ll = 0.0, rr = 0.0
        mutating func add(_ l: Double, _ r: Double, _ k: Double) {
            lr += (l * r - lr) * k; ll += (l * l - ll) * k; rr += (r * r - rr) * k
        }
        /// +1 mono, 0 unrelated, −1 out of phase. Silence counts as mono (nothing to cancel).
        var correlation: Double {
            let d = (ll * rr).squareRoot()
            return d > 1e-12 ? max(-1, min(1, lr / d)) : 1
        }
        /// Side energy share: 0 mono, 0.5 unrelated channels, 1 only side.
        var width: Double {
            let mid = ll + rr + 2 * lr, side = ll + rr - 2 * lr
            let t = mid + side
            return t > 1e-12 ? max(0, side / t) : 0
        }
        /// Positive = right louder, in dB.
        var balance: Double {
            if ll <= 1e-12 && rr <= 1e-12 { return 0 }
            if rr <= 1e-12 { return -.infinity }
            if ll <= 1e-12 { return .infinity }
            return 10 * log10(rr / ll)
        }
        var energy: Double { ll + rr }
    }

    private var bandFilters: [[FilterChain]]  // [band][channel]
    private let k: Double                      // one-pole step for a ~300 ms average
    private(set) var all = Averages()
    private(set) var bands = [Averages](repeating: Averages(), count: 4)
    /// The latest band-split sample per band (for the band-coloured stereo figure).
    private(set) var lastL = SIMD4<Float>(), lastR = SIMD4<Float>()

    init(sampleRate fs: Double) {
        k = 1 - exp(-1 / (0.3 * fs))
        func lr4(_ low: Bool, _ f: Double) -> [Biquad] {
            [Biquad.butterworth(lowPass: low, freq: f, sampleRate: fs), Biquad.butterworth(lowPass: low, freq: f, sampleRate: fs)]
        }
        let c = StereoMeter.crossovers
        let specs: [[Biquad]] = [
            lr4(true, c[0]),
            lr4(false, c[0]) + lr4(true, c[1]),
            lr4(false, c[1]) + lr4(true, c[2]),
            lr4(false, c[2]),
        ]
        bandFilters = specs.map { s in [FilterChain(stages: s), FilterChain(stages: s)] }
    }

    @inline(__always) mutating func process(left: Double, right: Double) {
        all.add(left, right, k)
        for b in 0..<4 {
            let l = bandFilters[b][0].process(left)
            let r = bandFilters[b][1].process(right)
            bands[b].add(l, r, k)
            lastL[b] = Float(l); lastR[b] = Float(r)
        }
    }

    mutating func reset() {
        all = Averages(); bands = [Averages](repeating: Averages(), count: 4)
        lastL = .zero; lastR = .zero
        for b in 0..<4 { for c in 0..<2 { for s in bandFilters[b][c].stages.indices { bandFilters[b][c].stages[s].reset() } } }
    }
}

/// Classic VU ballistics: full-wave rectified, two cascaded one-poles (τ 45 ms → 99 % in 300 ms),
/// scaled so a sine reads its peak level. 0 VU sits at `reference` dBFS (sine peak).
struct VUMeter {
    private let k: Double
    private var al = 0.0, ar = 0.0, bl = 0.0, br = 0.0

    init(sampleRate fs: Double) { k = 1 - exp(-1 / (0.045 * fs)) }

    @inline(__always) mutating func process(left: Double, right: Double) {
        al += (abs(left) * .pi / 2 - al) * k; bl += (al - bl) * k
        ar += (abs(right) * .pi / 2 - ar) * k; br += (ar - br) * k
    }

    /// Level in dBFS (sine peak) per channel.
    var levels: (Double, Double) { (dB(bl), dB(br)) }

    mutating func reset() { al = 0; ar = 0; bl = 0; br = 0 }
}
