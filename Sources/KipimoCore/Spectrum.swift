import Accelerate
import Foundation

/// What the spectrum shows.
public enum SpectrumView: String, CaseIterable, Codable, Sendable {
    case sum = "L+R"        // one line: the mono sum
    case leftRight = "L / R" // two lines
    case midSide = "M / S"   // two lines: mid and side
}

/// How quickly the spectrum line follows the music.
public enum SpectrumSpeed: String, CaseIterable, Codable, Sendable {
    case slow, normal, fast
}

/// FFT analyser: Hann window, 8192 points (16384 above 48 kHz), new frame every 1024 samples,
/// mapped to log-spaced display points from 10 Hz to 22 kHz (or half the sample rate). A full-scale sine reads 0 dB.
final class SpectrumAnalyzer {
    let sampleRate: Double
    let size: Int
    let hop = 1024
    static let pointCount = 384
    private(set) var frequencies: [Double] = []   // display point centres

    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let window: [Float]
    private let windowSum: Float
    private var ringL: [Float], ringR: [Float]
    private var write = 0, sinceHop = 0
    private var real: [Float], imag: [Float], frame: [Float]
    private var pointBins: [(lo: Double, hi: Double)] = [] // fractional bin range per display point

    var view: SpectrumView = .sum
    var tilt = 0.0           // dB per octave around 1 kHz (music sits flatter at +3 or +4.5)
    var speed = SpectrumSpeed.normal
    /// Show up to half the sample rate instead of 22 kHz.
    var full = false { didSet { if full != oldValue { makePoints() } } }
    private(set) var lineA: [Float]
    private(set) var lineB: [Float]
    private(set) var rawA: [Float]                // the latest frame as measured (spectrogram)
    private(set) var averageA: [Float]           // line A averaged over about a second
    private(set) var holdA: [Float]              // highest recent level per point (held 2 s, then falls)
    private var holdAge: [Double]

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        size = sampleRate > 48_000 ? 16_384 : 8192
        log2n = vDSP_Length(log2(Double(size)))
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        var w = [Float](repeating: 0, count: size)
        vDSP_hann_window(&w, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        window = w
        windowSum = w.reduce(0, +)
        ringL = [Float](repeating: 0, count: size)
        ringR = [Float](repeating: 0, count: size)
        real = [Float](repeating: 0, count: size / 2)
        imag = [Float](repeating: 0, count: size / 2)
        frame = [Float](repeating: 0, count: size)
        let n = SpectrumAnalyzer.pointCount
        lineA = [Float](repeating: -150, count: n)
        lineB = lineA; averageA = lineA; holdA = lineA; rawA = lineA
        holdAge = [Double](repeating: 0, count: n)
        makePoints()
    }

    private func makePoints() {
        let top = full ? sampleRate / 2 * 0.999 : min(22_000, sampleRate / 2 * 0.999)
        let n = SpectrumAnalyzer.pointCount
        let lo = log2(10.0), hi = log2(top)
        frequencies = (0..<n).map { pow(2, lo + (hi - lo) * Double($0) / Double(n - 1)) }
        let binHz = sampleRate / Double(size)
        let step = (hi - lo) / Double(n - 1)
        pointBins = frequencies.map { f in
            (lo: f * pow(2, -step / 2) / binHz, hi: f * pow(2, step / 2) / binHz)
        }
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Returns true when the display lines were updated.
    @inline(__always) func push(left: Float, right: Float) -> Bool {
        ringL[write] = left
        ringR[write] = right
        write += 1; if write == size { write = 0 }
        sinceHop += 1
        guard sinceHop >= hop else { return false }
        sinceHop = 0
        update()
        return true
    }

    private func update() {
        let dt = Double(hop) / sampleRate
        let a: [Float]
        switch view {
        case .sum:
            a = magnitudes { l, r in (l + r) * 0.5 }
        case .leftRight:
            a = magnitudes { l, _ in l }
            blend(&lineB, magnitudes { _, r in r }, dt)
        case .midSide:
            a = magnitudes { l, r in (l + r) * 0.5 }
            blend(&lineB, magnitudes { l, r in (l - r) * 0.5 }, dt)
        }
        blend(&lineA, a, dt)
        rawA = a
        // Average line (about 1 s) and peak hold (2 s, then 12 dB/s) follow the raw frame.
        let k = Float(1 - exp(-dt / 1.0))
        for i in a.indices {
            let v = max(a[i], -150)
            averageA[i] = averageA[i] < -140 ? v : averageA[i] + (v - averageA[i]) * k
            if v >= holdA[i] { holdA[i] = v; holdAge[i] = 0 } else {
                holdAge[i] += dt
                if holdAge[i] > 2 { holdA[i] = max(v, holdA[i] - Float(12 * dt)) }
            }
        }
    }

    private func blend(_ line: inout [Float], _ new: [Float], _ dt: Double) {
        switch speed {
        case .slow:   // averaged: about 1.5 s to settle
            let k = Float(1 - exp(-dt / 0.5))
            for i in line.indices { line[i] = line[i] < -140 ? new[i] : line[i] + (new[i] - line[i]) * k }
        case .normal: // every peak, falling 18 dB/s
            let r = Float(18 * dt)
            for i in line.indices { line[i] = max(new[i], line[i] - r) }
        case .fast:   // every hit
            let r = Float(90 * dt)
            for i in line.indices { line[i] = max(new[i], line[i] - r) }
        }
    }

    /// Display-point levels in dB for the chosen channel mix.
    private func magnitudes(_ mix: (Float, Float) -> Float) -> [Float] {
        for i in 0..<size {
            let j = (write + i) % size   // oldest first
            frame[i] = mix(ringL[j], ringR[j]) * window[i]
        }
        var power = [Float](repeating: 0, count: size / 2)
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                frame.withUnsafeBufferPointer { f in
                    f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(size / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                split.imagp[0] = 0 // packed Nyquist, unused
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(size / 2))
            }
        }
        // zrip returns 2·X[k]; amplitude of a sine = |X[k]|·2 / Σw  →  |zrip| / Σw.
        let scale = 1 / (windowSum * windowSum)
        var out = [Float](repeating: -150, count: SpectrumAnalyzer.pointCount)
        let last = Double(size / 2 - 1)
        for (i, range) in pointBins.enumerated() {
            var p: Float
            if range.hi - range.lo < 1 {
                // Narrower than a bin: interpolate between neighbours.
                let c = min(last, max(1, (range.lo + range.hi) / 2))
                let k = Int(c), frac = Float(c - Double(k))
                p = power[k] * (1 - frac) + power[min(k + 1, Int(last))] * frac
            } else {
                let a = max(1, Int(range.lo.rounded(.up))), b = min(Int(last), Int(range.hi))
                p = 0
                if a <= b { for k in a...b { p = max(p, power[k]) } }
            }
            var level = 10 * log10(max(p * scale, 1e-15))
            if tilt != 0 { level += Float(tilt * log2(frequencies[i] / 1000)) }
            out[i] = level
        }
        return out
    }

    func reset() {
        write = 0; sinceHop = 0
        for i in 0..<size { ringL[i] = 0; ringR[i] = 0 }
        lineA = [Float](repeating: -150, count: SpectrumAnalyzer.pointCount)
        lineB = lineA; averageA = lineA; holdA = lineA; rawA = lineA
        holdAge = [Double](repeating: 0, count: SpectrumAnalyzer.pointCount)
    }
}
