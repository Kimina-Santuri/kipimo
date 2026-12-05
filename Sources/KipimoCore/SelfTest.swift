import Foundation

/// Checks the meters against the EBU Tech 3341 / 3342 reference cases (synthesised here) and a few
/// known signals. Prints one line per check; returns false if any fails.
public enum SelfTest {
    struct Segment { let dbfs: Double; let seconds: Double }

    /// 1 kHz stereo sine (same in both channels) made of level segments.
    /// `fadeIn` (seconds) avoids the onset click, which really does overshoot between samples.
    static func sine(_ segs: [Segment], fs: Double, freq: Double = 1000, phase: Double = 0, rightSign: Float = 1, fadeIn: Double = 0) -> [Float] {
        var out: [Float] = []
        var n = 0
        let fadeN = fadeIn * fs
        for s in segs {
            let a = pow(10, s.dbfs / 20)
            for _ in 0..<Int(s.seconds * fs) {
                let g = Double(n) < fadeN ? 0.5 - 0.5 * cos(.pi * Double(n) / fadeN) : 1
                let v = Float(g * a * sin(2 * .pi * freq * Double(n) / fs + phase))
                out.append(v); out.append(v * rightSign)
                n += 1
            }
        }
        return out
    }

    static func run(_ a: Analyzer, _ lr: [Float]) -> Snapshot {
        lr.withUnsafeBufferPointer { p in
            var i = 0
            while i < lr.count / 2 {
                let n = min(4096, lr.count / 2 - i)
                a.process(p.baseAddress! + 2 * i, frames: n)
                i += n
            }
        }
        return a.snapshot()
    }

    public static func runAll(log: (String) -> Void = { print($0) }) -> Bool {
        var ok = true
        func check(_ name: String, _ got: Double, _ want: Double, _ tol: Double) {
            let pass = abs(got - want) <= tol
            ok = ok && pass
            log(String(format: "%@  %@: %.2f (want %.2f ± %.2f)", pass ? "ok  " : "FAIL", name, got, want, tol))
        }

        for fs in [44_100.0, 48_000.0, 96_000.0] {
            log("— \(Int(fs)) Hz")
            // Tech 3341 case 1 and 2: steady sine, M/S/I all equal the level.
            for level in [-23.0, -33.0] {
                let s = run(Analyzer(sampleRate: fs), sine([Segment(dbfs: level, seconds: 20)], fs: fs))
                check("3341 sine \(Int(level)) dBFS momentary", s.momentary, level, 0.1)
                check("3341 sine \(Int(level)) dBFS short-term", s.shortTerm, level, 0.1)
                check("3341 sine \(Int(level)) dBFS integrated", s.integrated, level, 0.1)
            }
            // Case 3: relative gate drops the quiet parts.
            var s = run(Analyzer(sampleRate: fs), sine([.init(dbfs: -36, seconds: 10), .init(dbfs: -23, seconds: 60), .init(dbfs: -36, seconds: 10)], fs: fs))
            check("3341 case 3 integrated", s.integrated, -23, 0.1)
            // Case 4: absolute gate too.
            s = run(Analyzer(sampleRate: fs), sine([.init(dbfs: -72, seconds: 10), .init(dbfs: -36, seconds: 10), .init(dbfs: -23, seconds: 60),
                                                    .init(dbfs: -36, seconds: 10), .init(dbfs: -72, seconds: 10)], fs: fs))
            check("3341 case 4 integrated", s.integrated, -23, 0.1)
            // Tech 3342 LRA cases.
            let lra: [([Segment], Double)] = [
                ([.init(dbfs: -20, seconds: 20), .init(dbfs: -30, seconds: 20)], 10),
                ([.init(dbfs: -20, seconds: 20), .init(dbfs: -15, seconds: 20)], 5),
                ([.init(dbfs: -40, seconds: 20), .init(dbfs: -20, seconds: 20)], 20),
                ([.init(dbfs: -50, seconds: 20), .init(dbfs: -35, seconds: 20), .init(dbfs: -20, seconds: 20),
                  .init(dbfs: -35, seconds: 20), .init(dbfs: -50, seconds: 20)], 15),
            ]
            for (i, c) in lra.enumerated() {
                check("3342 case \(i + 1) LRA", run(Analyzer(sampleRate: fs), sine(c.0, fs: fs)).loudnessRange, c.1, 1)
            }
            // True peak: a sine at fs/4 sampled 45° off its crest has samples 3.01 dB under the real peak.
            s = run(Analyzer(sampleRate: fs), sine([.init(dbfs: -6.0206, seconds: 1)], fs: fs, freq: fs / 4, phase: .pi / 4, fadeIn: 0.05))
            check("true peak fs/4 sine (−6.02 dB peak)", s.truePeakMax, -6.02, 0.05)
            s = run(Analyzer(sampleRate: fs), sine([.init(dbfs: 0, seconds: 1)], fs: fs, freq: 997, fadeIn: 0.05))
            check("true peak 997 Hz 0 dBFS sine", s.truePeakMax, 0, 0.1)
            // High tone near the top of the band (most of the inter-sample overshoot lives here).
            s = run(Analyzer(sampleRate: fs), sine([.init(dbfs: -3, seconds: 1)], fs: fs, freq: min(15_000, fs * 0.3), phase: 0.3, fadeIn: 0.05))
            check("true peak \(Int(min(15_000, fs * 0.3))) Hz −3 dBFS sine", s.truePeakMax, -3, 0.15)
        }

        log("— meters at 48000 Hz")
        let fs = 48_000.0
        var a = Analyzer(sampleRate: fs)
        var s = run(a, sine([.init(dbfs: -18, seconds: 4)], fs: fs))
        check("VU: −18 dBFS sine reads −18", s.vu.0, -18, 0.2)
        check("VU mid: −18 dBFS mono sine", s.vuMid, -18, 0.2)
        check("sample peak max: −18 dBFS sine", s.samplePeakMax, -18, 0.05)
        // A 1 kHz sine in both channels reads its peak level in LUFS (−3.01 per channel, +3.01 for two), so PSR 0.
        check("PSR: stereo sine", s.psr, 0, 0.1)
        check("RMS: −18 dBFS sine (sine-peak scale)", s.rms.0, -18, 0.2)
        check("correlation: mono", s.correlation, 1, 0.01)
        check("width: mono", s.width, 0, 0.01)
        s = run(Analyzer(sampleRate: fs), sine([.init(dbfs: -18, seconds: 2)], fs: fs, rightSign: -1))
        check("correlation: polarity flipped", s.correlation, -1, 0.01)
        check("width: side only", s.width, 1, 0.01)
        // Unrelated noise left and right.
        var rng = SystemRandomNumberGenerator()
        var noise = [Float](repeating: 0, count: Int(fs) * 4)
        for i in noise.indices { noise[i] = Float.random(in: -0.3...0.3, using: &rng) }
        s = run(Analyzer(sampleRate: fs), noise)
        check("correlation: unrelated noise", s.correlation, 0, 0.1)
        check("width: unrelated noise", s.width, 0.5, 0.05)
        // Band split: a 60 Hz tone in phase, a 3 kHz tone out of phase.
        var mix = [Float]()
        for n in 0..<Int(fs * 2) {
            let lo = 0.3 * sin(2 * .pi * 60 * Double(n) / fs), hi = 0.3 * sin(2 * .pi * 3000 * Double(n) / fs)
            mix.append(Float(lo + hi)); mix.append(Float(lo - hi))
        }
        s = run(Analyzer(sampleRate: fs), mix)
        check("band Low correlation (60 Hz in phase)", s.bandCorrelation[0], 1, 0.05)
        check("band High correlation (3 kHz flipped)", s.bandCorrelation[2], -1, 0.05)
        // Spectrum: a −6 dBFS 1 kHz sine peaks near 1 kHz at about −6 dB.
        a = Analyzer(sampleRate: fs)
        s = run(a, sine([.init(dbfs: -6, seconds: 1)], fs: fs))
        if let i = s.spectrumA.indices.max(by: { s.spectrumA[$0] < s.spectrumA[$1] }) {
            check("spectrum peak frequency (Hz)", s.spectrumFrequencies[i], 1000, 30)
            // Between FFT bins the Hann window reads up to 1.42 dB low (scalloping).
            check("spectrum peak level", Double(s.spectrumA[i]), -6.7, 0.75)
        }
        log("— reset and boundary regressions")
        // Snapshot peaks, display histories, and partial columns must all start fresh.
        a = Analyzer(sampleRate: fs)
        _ = run(a, sine([.init(dbfs: -2, seconds: 0.503)], fs: fs))
        a.resetAll()
        s = a.snapshot()
        check("full reset clears snapshot peaks", s.samplePeak.0.isFinite || s.truePeak.0.isFinite ? 1 : 0, 0, 0)
        check("full reset clears vectors", Double(s.vectorscope.filter { $0 != .zero }.count + s.bandScope.flatMap { $0 }.filter { $0 != .zero }.count), 0, 0)
        check("full reset clears scope time", s.scopeEndSeconds, 0, 0)
        let silence = [Float](repeating: 0, count: 960)
        s = run(a, silence)
        check("fresh scope starts from zero", s.scopeEndSeconds, 0.01, 1 / fs)
        check("fresh scope contains no old peaks", Double(s.scopeMax.map { abs($0) }.max() ?? 0), 0, 0)

        // A new measurement cannot inherit a previous loud section's PSR or peak maxima.
        a = Analyzer(sampleRate: fs)
        _ = run(a, sine([.init(dbfs: -2, seconds: 0.5), .init(dbfs: -40, seconds: 0.1)], fs: fs))
        a.resetLoudness()
        s = run(a, sine([.init(dbfs: -40, seconds: 0.5)], fs: fs))
        check("loudness reset clears PSR history", s.psr, 0, 0.1)
        check("loudness reset clears peak filter history", s.truePeakMax, -40, 0.1)
        a = Analyzer(sampleRate: fs)
        _ = run(a, sine([.init(dbfs: -2, seconds: 0.5)], fs: fs))
        a.resetLoudness()
        s = run(a, sine([.init(dbfs: -40, seconds: 0.5)], fs: fs))
        check("immediate reset rejects the old loud peak", s.truePeakMax, -40, 0.1)

        var stereo = StereoMeter(sampleRate: fs)
        for _ in 0..<48000 { stereo.process(left: 0.5, right: 0) }
        check("left-only balance", stereo.all.balance == -.infinity ? 1 : 0, 1, 0)
        stereo.reset()
        for _ in 0..<48000 { stereo.process(left: 0, right: 0.5) }
        check("right-only balance", stereo.all.balance == .infinity ? 1 : 0, 1, 0)
        stereo.reset()
        check("silent balance remains centred", stereo.all.balance, 0, 0)

        for rate in [44_100.0, 48_000.0, 96_000.0] {
            a = Analyzer(sampleRate: rate)
            var spike = [Float](repeating: 0, count: 9600)
            spike[spike.count - 1] = 1; spike[spike.count - 2] = 1
            _ = run(a, spike)
            a.finish(); s = a.snapshot()
            check("EOF true peak at \(Int(rate)) Hz", s.truePeakMax, 0, 0.001)
            check("EOF drain keeps duration at \(Int(rate)) Hz", s.measuredSeconds, 4800 / rate, 1e-10)
            let before = (s.integrated, s.momentary, s.scopeEndSeconds)
            a.finish(); s = a.snapshot()
            check("EOF drain is idempotent at \(Int(rate)) Hz", s.truePeakMax, 0, 0.001)
            check("EOF drain leaves scope untouched at \(Int(rate)) Hz", s.scopeEndSeconds, before.2, 0)
        }
        // A steady high-frequency tone ending just before its next reconstructed crest needs
        // interpolation beyond the last sample, not merely a sample-peak fallback.
        var peak = TruePeakMeter(sampleRate: fs)
        let tone = sine([.init(dbfs: -6.0206, seconds: 0.05)], fs: fs, freq: fs / 4, phase: .pi / 4)
        for i in stride(from: 0, to: tone.count, by: 2) { _ = peak.process(left: Double(tone[i]), right: Double(tone[i+1])) }
        // Abruptly truncating this tone creates a real reconstruction overshoot. Compare
        // against explicitly zero-padding a copy rather than assuming an infinite sine.
        var paddedPeak = peak
        var expectedTail = 0.0
        for _ in 0..<64 {
            expectedTail = max(expectedTail, paddedPeak.process(left: 0, right: 0).0)
        }
        let drainedPeak = peak.finish().0
        check("EOF drain matches zero-padded reference", drainedPeak, expectedTail, 1e-12)
        check("EOF drain reconstructs inter-sample crest", drainedPeak > 0.49 ? 1 : 0, 1, 0)

        log("— exact running distribution regressions")
        var distribution = EnergyDistribution()
        var energies: [Double] = []
        var seed: UInt64 = 7
        for _ in 0..<36_000 {
            seed = seed &* 6364136223846793005 &+ 1
            let energy = pow(10, (-75 + Double((seed >> 32) % 7000) / 100) / 10)
            energies.append(energy); distribution.insert(energy)
        }
        for gate in [0, 1.1724653045822964e-7, 1e-4, 1e-2, 1.0] {
            let kept = energies.filter { $0 > gate }.sorted()
            let actual = distribution.above(gate)
            check("distribution count gate \(gate)", Double(actual.count), Double(kept.count), 0)
            check("distribution sum gate \(gate)", actual.sum, kept.reduce(0,+), 1e-9)
            if !kept.isEmpty {
                for p in [0.1, 0.95] {
                    let expected = kept[Int((Double(kept.count-1)*p).rounded())]
                    check("distribution percentile \(p) gate \(gate)", distribution.percentile(p, above: gate) ?? -1, expected, 0)
                }
            }
        }
        var ties = EnergyDistribution()
        for _ in 0..<1000 { ties.insert(0.01) }
        check("distribution retains repeated energies", Double(ties.above(0).count), 1000, 0)
        check("strict gate excludes ties", Double(ties.above(0.01).count), 0, 0)
        ties.reset(); check("distribution reset", Double(ties.count), 0, 0)

        log(ok ? "All checks passed." : "Some checks FAILED.")
        return ok
    }
}
