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
    private(set) var gatingBlocks: [Double] = [] // 400 ms block energies, one per 100 ms (75 % overlap)
    private(set) var shortTermValues: [Double] = [] // 3 s energies, one per 100 ms, for LRA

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
            gatingBlocks.append(e)
        }
        if subFilled >= 30 {
            let e = mean(last: 30)
            shortTerm = Self.lufs(e)
            maxShortTerm = max(maxShortTerm, shortTerm)
            shortTermValues.append(e)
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
        let absGate = 1.1724653045822964e-7 // energy at −70 LUFS: 10^((−70 + 0.691) / 10)
        var sum = 0.0, n = 0
        for e in gatingBlocks where e > absGate { sum += e; n += 1 }
        guard n > 0 else { return -.infinity }
        let relGate = sum / Double(n) * 0.1  // −10 LU
        sum = 0; n = 0
        for e in gatingBlocks where e > absGate && e > relGate { sum += e; n += 1 }
        return n > 0 ? Self.lufs(sum / Double(n)) : -.infinity
    }

    /// Loudness range in LU (EBU Tech 3342): spread of gated short-term values, 10th to 95th percentile.
    var loudnessRange: Double {
        let absGate = 1.1724653045822964e-7
        var kept = shortTermValues.filter { $0 > absGate }
        guard !kept.isEmpty else { return 0 }
        let relGate = kept.reduce(0, +) / Double(kept.count) * 0.01  // −20 LU
        kept = kept.filter { $0 > relGate }
        guard kept.count > 1 else { return 0 }
        let sorted = kept.map { Self.lufs($0) }.sorted()
        func pct(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))] }
        return pct(0.95) - pct(0.10)
    }

    mutating func reset() {
        for i in 0..<2 { shelf[i].reset(); highPass[i].reset() }
        subSum = 0; subCount = 0
        subBlocks = Array(repeating: 0, count: 30); subIndex = 0; subFilled = 0
        gatingBlocks.removeAll(keepingCapacity: true)
        shortTermValues.removeAll(keepingCapacity: true)
        momentary = -.infinity; shortTerm = -.infinity
        maxMomentary = -.infinity; maxShortTerm = -.infinity
    }
}
