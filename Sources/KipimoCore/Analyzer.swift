import Foundation

/// Everything the bar draws, copied out under a lock so the UI never waits on the audio side.
public struct Snapshot: Sendable {
    public var sampleRate = 48_000.0
    // Loudness
    public var momentary = -Double.infinity, shortTerm = -Double.infinity, integrated = -Double.infinity
    public var loudnessRange = 0.0
    public var maxMomentary = -Double.infinity, maxShortTerm = -Double.infinity
    public var truePeakMax = -Double.infinity                 // dBTP since reset
    public var samplePeakMax = -Double.infinity               // dBFS since reset
    public var psr = -Double.infinity                         // peak to short-term ratio: true peak of the last 3 s − short-term, LU
    public var truePeak = (-Double.infinity, -Double.infinity) // dBTP since the last snapshot, per channel
    public var samplePeak = (-Double.infinity, -Double.infinity)
    public var rms = (-Double.infinity, -Double.infinity)      // ~300 ms, dBFS (sine peak scale, like VU)
    public var shortTermHistory: [Float] = []                  // last 60 s, one per 100 ms
    public var measuredSeconds = 0.0
    // VU
    public var vu = (-Double.infinity, -Double.infinity)       // dBFS sine peak; the UI subtracts the reference
    public var vuMid = -Double.infinity
    // Spectrum
    public var spectrumView = SpectrumView.sum
    public var spectrumFrequencies: [Double] = []
    public var spectrumA: [Float] = [], spectrumB: [Float] = []
    public var spectrumAverage: [Float] = [], spectrumHold: [Float] = []   // for line A
    public var spectrumRaw: [Float] = []        // latest frame, unsmoothed (spectrogram)
    public var spectrumFrame = 0                // counts analyser frames, so the spectrogram knows what's new
    // Stereo
    public var correlation = 1.0, width = 0.0, balance = 0.0
    public var bandCorrelation = [Double](repeating: 1, count: 4)
    public var bandWidth = [Double](repeating: 0, count: 4)
    public var bandEnergy = [Double](repeating: 0, count: 4)
    public var vectorscope: [SIMD2<Float>] = []                // recent (L, R) pairs
    public var bandScope: [[SIMD2<Float>]] = []                // the same per band (Low, Mid, High, Air), every 4th sample
    // Scope: min/max of the mono sum per 32-sample column, oldest first
    public var scopeMin: [Float] = [], scopeMax: [Float] = []
    /// Per column, the level of the mono sum in three bands (RMS on the sine-peak scale): lows < 150 Hz, mids to 1.5 kHz,
    /// highs above. For DJ-style waveforms.
    public var scopeLow: [Float] = [], scopeMid: [Float] = [], scopeHigh: [Float] = []
    public var scopeColumnSeconds = 32.0 / 48_000
    public var scopeEndSeconds = 0.0          // running time of the newest column (for a grid that scrolls with it)
    public init() {}
}

/// Feeds every meter. Call `process` from one thread; `snapshot()` and the setters from any thread.
public final class Analyzer: @unchecked Sendable {
    public let sampleRate: Double
    private let lock = NSLock()
    private var loudness: LoudnessMeter
    private var truePeak: TruePeakMeter
    private var vuMeter: VUMeter
    private var vuMidMeter: VUMeter
    private var spMax = 0.0
    private var tpBlock = 0.0
    private var tpBlocks = [Double](repeating: 0, count: 30), tpBlockPos = 0   // 3 s of 100 ms true-peak maxima
    private var stereo: StereoMeter
    private let spectrum: SpectrumAnalyzer
    private var tpMax = 0.0
    private var tpIgnore = 0   // samples left in which true peak isn't counted (capture just started)
    private var tpSince = (0.0, 0.0), spSince = (0.0, 0.0)
    private var history: [Float]
    private var historyPos = 0, historyCount = 0
    private var frames = 0
    private var msL = 0.0, msR = 0.0
    private let msK: Double
    // vectorscope ring (every 2nd sample)
    private var vecRing: [SIMD2<Float>]
    private var vecPos = 0, vecTick = 0
    static let bandScopeCount = 512
    private var bandRing = [SIMD2<Float>](repeating: .zero, count: 4 * 512)
    private var bandPos = 0, bandTick = 0
    private var spectrumFrames = 0
    // scope ring of columns
    static let scopeColumn = 32
    private var scopeMinRing: [Float], scopeMaxRing: [Float]
    private var scopeLowRing: [Float], scopeMidRing: [Float], scopeHighRing: [Float]
    private var colLow: Float = 0, colMid: Float = 0, colHigh: Float = 0
    private var scopePos = 0, scopeFilled = 0, scopeColumns = 0
    private var colMin = Float.greatestFiniteMagnitude, colMax = -Float.greatestFiniteMagnitude, colCount = 0
    public var scopeSeconds = 2.0 { didSet { scopeSeconds = min(8, max(0.01, scopeSeconds)) } }

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        loudness = LoudnessMeter(sampleRate: sampleRate)
        truePeak = TruePeakMeter(sampleRate: sampleRate)
        vuMeter = VUMeter(sampleRate: sampleRate)
        vuMidMeter = VUMeter(sampleRate: sampleRate)
        stereo = StereoMeter(sampleRate: sampleRate)
        spectrum = SpectrumAnalyzer(sampleRate: sampleRate)
        history = [Float](repeating: -.infinity, count: 600)
        msK = 1 - exp(-1 / (0.3 * sampleRate))
        vecRing = [SIMD2<Float>](repeating: .zero, count: 2048)
        let cols = Int(8 * sampleRate) / Analyzer.scopeColumn + 1
        scopeMinRing = [Float](repeating: 0, count: cols)
        scopeMaxRing = [Float](repeating: 0, count: cols)
        scopeLowRing = scopeMaxRing; scopeMidRing = scopeMaxRing; scopeHighRing = scopeMaxRing
    }

    public var spectrumView: SpectrumView {
        get { lock.withLock { spectrum.view } }
        set { lock.withLock { spectrum.view = newValue } }
    }
    public var spectrumSpeed: SpectrumSpeed {
        get { lock.withLock { spectrum.speed } }
        set { lock.withLock { spectrum.speed = newValue } }
    }
    public var spectrumFull: Bool {
        get { lock.withLock { spectrum.full } }
        set { lock.withLock { spectrum.full = newValue } }
    }
    public var spectrumTilt: Double {
        get { lock.withLock { spectrum.tilt } }
        set { lock.withLock { spectrum.tilt = newValue } }
    }

    /// Interleaved stereo float frames.
    public func process(_ lr: UnsafePointer<Float>, frames n: Int) {
        lock.lock(); defer { lock.unlock() }
        for i in 0..<n {
            let lf = lr[2 * i], rf = lr[2 * i + 1]
            let l = Double(lf), r = Double(rf)
            var tp = truePeak.process(left: l, right: r)
            let ignoring = tpIgnore > 0
            if ignoring { tpIgnore -= 1; tp = (0, 0) }
            // A true peak can never be lower than a sample peak, including at file boundaries.
            if !ignoring { tp = (max(tp.0, abs(l)), max(tp.1, abs(r))) }
            tpBlock = max(tpBlock, max(tp.0, tp.1))
            if loudness.process(left: l, right: r) {
                history[historyPos] = Float(loudness.shortTerm)
                historyPos = (historyPos + 1) % history.count
                historyCount = min(historyCount + 1, history.count)
                tpBlocks[tpBlockPos] = tpBlock; tpBlockPos = (tpBlockPos + 1) % tpBlocks.count; tpBlock = 0
            }
            tpSince.0 = max(tpSince.0, tp.0); tpSince.1 = max(tpSince.1, tp.1)
            tpMax = max(tpMax, max(tp.0, tp.1))
            spSince.0 = max(spSince.0, abs(l)); spSince.1 = max(spSince.1, abs(r))
            spMax = max(spMax, max(abs(l), abs(r)))
            msL += (l * l - msL) * msK; msR += (r * r - msR) * msK
            vuMeter.process(left: l, right: r)
            let mid = (l + r) * 0.5
            vuMidMeter.process(left: mid, right: mid)
            stereo.process(left: l, right: r)
            if spectrum.push(left: lf, right: rf) { spectrumFrames += 1 }
            bandTick += 1
            if bandTick == 4 {
                bandTick = 0
                let bl = stereo.lastL, br = stereo.lastR
                for b in 0..<4 { bandRing[b * Analyzer.bandScopeCount + bandPos] = SIMD2(bl[b], br[b]) }
                bandPos = (bandPos + 1) % Analyzer.bandScopeCount
            }

            vecTick += 1
            if vecTick == 2 {
                vecTick = 0
                vecRing[vecPos] = SIMD2(lf, rf)
                vecPos = (vecPos + 1) % vecRing.count
            }
            let m = (lf + rf) * 0.5
            colMin = min(colMin, m); colMax = max(colMax, m); colCount += 1
            let bl = stereo.lastL, br = stereo.lastR
            let lo = (bl[0] + br[0]) * 0.5, mi = (bl[1] + br[1]) * 0.5, hi = (bl[2] + br[2] + bl[3] + br[3]) * 0.5
            colLow += lo * lo; colMid += mi * mi; colHigh += hi * hi
            if colCount == Analyzer.scopeColumn {
                scopeMinRing[scopePos] = colMin; scopeMaxRing[scopePos] = colMax
                let k = 2 / Float(Analyzer.scopeColumn)   // mean square × 2 → sine-peak scale
                scopeLowRing[scopePos] = (colLow * k).squareRoot()
                scopeMidRing[scopePos] = (colMid * k).squareRoot()
                scopeHighRing[scopePos] = (colHigh * k).squareRoot()
                colLow = 0; colMid = 0; colHigh = 0
                scopePos = (scopePos + 1) % scopeMinRing.count
                scopeFilled = min(scopeFilled + 1, scopeMinRing.count)
                scopeColumns += 1
                colMin = .greatestFiniteMagnitude; colMax = -.greatestFiniteMagnitude; colCount = 0
            }
        }
        frames += n
    }

    /// Copies the current state. Peaks "since the last snapshot" restart.
    public func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        var s = Snapshot()
        s.sampleRate = sampleRate
        s.momentary = loudness.momentary
        s.shortTerm = loudness.shortTerm
        s.integrated = loudness.integrated
        s.loudnessRange = loudness.loudnessRange
        s.maxMomentary = loudness.maxMomentary
        s.maxShortTerm = loudness.maxShortTerm
        s.truePeakMax = dB(tpMax)
        s.samplePeakMax = dB(spMax)
        let st = loudness.shortTerm
        let tp3 = max(tpBlock, tpBlocks.max() ?? 0)
        s.psr = st.isFinite && tp3 > 0 ? dB(tp3) - st : -.infinity
        s.truePeak = (dB(tpSince.0), dB(tpSince.1))
        s.samplePeak = (dB(spSince.0), dB(spSince.1))
        tpSince = (0, 0); spSince = (0, 0)
        // RMS on the sine-peak scale (+3 dB), so it lines up with peaks and VU.
        s.rms = (powerDB(msL * 2), powerDB(msR * 2))
        s.measuredSeconds = Double(frames) / sampleRate
        s.shortTermHistory = (0..<historyCount).map { history[(historyPos - historyCount + $0 + history.count) % history.count] }
        s.vu = vuMeter.levels
        s.vuMid = vuMidMeter.levels.0
        s.spectrumView = spectrum.view
        s.spectrumFrequencies = spectrum.frequencies
        s.spectrumA = spectrum.lineA
        s.spectrumB = spectrum.view == .sum ? [] : spectrum.lineB
        s.spectrumAverage = spectrum.averageA
        s.spectrumHold = spectrum.holdA
        s.spectrumRaw = spectrum.rawA
        s.spectrumFrame = spectrumFrames
        let bn = Analyzer.bandScopeCount
        s.bandScope = (0..<4).map { b in (0..<bn).map { bandRing[b * bn + (bandPos + $0) % bn] } }
        s.correlation = stereo.all.correlation
        s.width = stereo.all.width
        s.balance = stereo.all.balance
        s.bandCorrelation = stereo.bands.map(\.correlation)
        s.bandWidth = stereo.bands.map(\.width)
        s.bandEnergy = stereo.bands.map(\.energy)
        s.vectorscope = (0..<vecRing.count).map { vecRing[(vecPos + $0) % vecRing.count] }
        let want = min(scopeFilled, Int(scopeSeconds * sampleRate) / Analyzer.scopeColumn)
        let n = scopeMinRing.count
        s.scopeMin = (0..<want).map { scopeMinRing[(scopePos - want + $0 + n) % n] }
        s.scopeMax = (0..<want).map { scopeMaxRing[(scopePos - want + $0 + n) % n] }
        s.scopeLow = (0..<want).map { scopeLowRing[(scopePos - want + $0 + n) % n] }
        s.scopeMid = (0..<want).map { scopeMidRing[(scopePos - want + $0 + n) % n] }
        s.scopeHigh = (0..<want).map { scopeHighRing[(scopePos - want + $0 + n) % n] }
        s.scopeColumnSeconds = Double(Analyzer.scopeColumn) / sampleRate
        s.scopeEndSeconds = Double(scopeColumns) * s.scopeColumnSeconds
        return s
    }

    /// Joining a sound mid-way looks like a click to the oversampler; call when listening (re)starts.
    public func ignoreTruePeak(seconds: Double = 0.05) {
        lock.withLock { tpIgnore = Int(seconds * sampleRate); truePeak.reset() }
    }

    /// Drain only the true-peak interpolator when a finite file ends. Duration, loudness,
    /// spectrum and scope do not gain any synthetic samples. Calling twice is harmless.
    public func finish() {
        lock.withLock {
            let p = truePeak.finish()
            guard tpIgnore == 0 else { return }
            tpSince = (max(tpSince.0, p.0), max(tpSince.1, p.1))
            tpMax = max(tpMax, p.0, p.1)
            tpBlock = max(tpBlock, p.0, p.1)
        }
    }

    private func resetMeasurement() {
        loudness.reset(); truePeak.reset()
        tpMax = 0; spMax = 0; tpSince = (0, 0); spSince = (0, 0); tpIgnore = 0
        tpBlock = 0; tpBlocks = [Double](repeating: 0, count: tpBlocks.count); tpBlockPos = 0
        frames = 0
        history = [Float](repeating: -.infinity, count: history.count)
        historyPos = 0; historyCount = 0
    }

    /// Starts integrated loudness, LRA, PSR and peak maxima again. Visual history continues.
    public func resetLoudness() { lock.withLock { resetMeasurement() } }

    /// Everything, including filters, visual histories and partial columns.
    public func resetAll() {
        lock.withLock {
            resetMeasurement(); vuMeter.reset(); vuMidMeter.reset(); stereo.reset(); spectrum.reset()
            msL = 0; msR = 0
            vecRing = [SIMD2<Float>](repeating: .zero, count: vecRing.count); vecPos = 0; vecTick = 0
            bandRing = [SIMD2<Float>](repeating: .zero, count: bandRing.count); bandPos = 0; bandTick = 0
            spectrumFrames = 0
            scopeMinRing = [Float](repeating: 0, count: scopeMinRing.count)
            scopeMaxRing = scopeMinRing; scopeLowRing = scopeMinRing; scopeMidRing = scopeMinRing; scopeHighRing = scopeMinRing
            scopePos = 0; scopeFilled = 0; scopeColumns = 0
            colLow = 0; colMid = 0; colHigh = 0
            colMin = .greatestFiniteMagnitude; colMax = -.greatestFiniteMagnitude; colCount = 0
        }
    }
}
