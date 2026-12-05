import Foundation

/// Loudness after ITU-R BS.1770-4 and EBU R 128 / Tech 3341-3342: momentary (400 ms), short-term (3 s),
/// gated integrated loudness and loudness range (LRA). Stereo input; both channels weigh 1.
struct LoudnessMeter {
    let sampleRate: Double
    private var shelf: [Biquad], highPass: [Biquad]
    private let subBlockLength: Int              // 100 ms of samples
    private var subSum = 0.0, subCount = 0
    private var subBlocks: [Double]              // ring of the last 30 sub-block mean energies (3 s)
    private var subIndex = 0, subFilled = 0
    private var gatingBlocks = EnergyDistribution()
    private var shortTermValues = EnergyDistribution()
    private static let absoluteGate = 1.1724653045822964e-7

    private(set) var momentary = -Double.infinity
    private(set) var shortTerm = -Double.infinity
    private(set) var maxMomentary = -Double.infinity
    private(set) var maxShortTerm = -Double.infinity

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        shelf = [Biquad.kShelf(sampleRate: sampleRate), Biquad.kShelf(sampleRate: sampleRate)]
        highPass = [Biquad.kHighPass(sampleRate: sampleRate), Biquad.kHighPass(sampleRate: sampleRate)]
        subBlockLength = max(1, Int((sampleRate / 10).rounded()))
        subBlocks = Array(repeating: 0, count: 30)
    }

    /// LUFS from a mean-square energy summed over channels.
    @inline(__always) static func lufs(_ energy: Double) -> Double {
        energy > 0 ? -0.691 + 10 * log10(energy) : -.infinity
    }

    /// Returns true when a 100 ms step finished (momentary and short-term changed).
    @discardableResult
    @inline(__always) mutating func process(left: Double, right: Double) -> Bool {
        let l = highPass[0].process(shelf[0].process(left))
        let r = highPass[1].process(shelf[1].process(right))
        subSum += l * l + r * r
        subCount += 1
        guard subCount == subBlockLength else { return false }
        finishSubBlock()
        return true
    }

    private mutating func finishSubBlock() {
        subBlocks[subIndex] = subSum / Double(subCount)
        subIndex = (subIndex + 1) % subBlocks.count
        subFilled = min(subFilled + 1, subBlocks.count)
        subSum = 0; subCount = 0

        if subFilled >= 4 {
            let e = mean(last: 4)
            momentary = Self.lufs(e)
            maxMomentary = max(maxMomentary, momentary)
            if e > Self.absoluteGate { gatingBlocks.insert(e) }
        }
        if subFilled >= 30 {
            let e = mean(last: 30)
            shortTerm = Self.lufs(e)
            maxShortTerm = max(maxShortTerm, shortTerm)
            if e > Self.absoluteGate { shortTermValues.insert(e) }
        } else if subFilled >= 4 {
            // Before 3 s, show what there is so the number doesn't sit empty.
            shortTerm = Self.lufs(mean(last: subFilled))
        }
    }

    private func mean(last n: Int) -> Double {
        var s = 0.0
        for k in 1...n { s += subBlocks[(subIndex - k + subBlocks.count) % subBlocks.count] }
        return s / Double(n)
    }

    /// Gated integrated loudness (absolute gate −70 LUFS, relative gate −10 LU).
    var integrated: Double {
        let absolute = gatingBlocks.above(Self.absoluteGate)
        guard absolute.count > 0 else { return -.infinity }
        let threshold = max(Self.absoluteGate, absolute.sum / Double(absolute.count) * 0.1)
        let gated = gatingBlocks.above(threshold)
        return gated.count > 0 ? Self.lufs(gated.sum / Double(gated.count)) : -.infinity
    }

    /// Exact 10th/95th percentiles after the EBU absolute and relative gates.
    var loudnessRange: Double {
        let absolute = shortTermValues.above(Self.absoluteGate)
        guard absolute.count > 0 else { return 0 }
        let threshold = max(Self.absoluteGate, absolute.sum / Double(absolute.count) * 0.01)
        guard let lo = shortTermValues.percentile(0.10, above: threshold),
              let hi = shortTermValues.percentile(0.95, above: threshold) else { return 0 }
        return Self.lufs(hi) - Self.lufs(lo)
    }

    mutating func reset() {
        for i in 0..<2 { shelf[i].reset(); highPass[i].reset() }
        subSum = 0; subCount = 0
        subBlocks = Array(repeating: 0, count: 30); subIndex = 0; subFilled = 0
        gatingBlocks.reset()
        shortTermValues.reset()
        momentary = -.infinity; shortTerm = -.infinity
        maxMomentary = -.infinity; maxShortTerm = -.infinity
    }
}
