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
        log(ok ? "All checks passed." : "Some checks FAILED.")
        return ok
    }
}
