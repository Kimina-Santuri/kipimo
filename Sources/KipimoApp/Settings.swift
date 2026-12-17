import AppKit
import KipimoCore

enum Module: String, CaseIterable {
    case loudness, vu, spectrum, spectrogram, stereo, correlation, scope
    var title: String {
        switch self {
        case .loudness: return "Loudness"
        case .vu: return "VU"
        case .spectrum: return "Spectrum"
        case .spectrogram: return "Spectrogram"
        case .stereo: return "Stereo"
        case .correlation: return "Correlation"
        case .scope: return "Scope"
        }
    }
}

enum Placement: String { case dock, floating }

/// Every choice, kept in UserDefaults.
final class Settings {
    private let d = UserDefaults.standard
    var onChange: (() -> Void)?
    private func changed() { onChange?() }

    var placement: Placement {
        get { Placement(rawValue: d.string(forKey: "placement") ?? "") ?? .dock }
        set { d.set(newValue.rawValue, forKey: "placement"); changed() }
    }
    var source: Source {
        get { (d.data(forKey: "source")).flatMap { try? JSONDecoder().decode(Source.self, from: $0) } ?? .live }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "source"); changed() }
    }
    func isShown(_ m: Module) -> Bool { !(d.object(forKey: "hide.\(m.rawValue)") as? Bool ?? false) }
    func setShown(_ m: Module, _ on: Bool) { d.set(!on, forKey: "hide.\(m.rawValue)"); changed() }

    var barHeight: CGFloat {
        get { let v = d.double(forKey: "barHeight"); return v > 0 ? v : 124 }
        set { d.set(Double(newValue), forKey: "barHeight"); changed() }
    }
    /// Integrated loudness target in LUFS.
    var target: Double {
        get { d.object(forKey: "target") as? Double ?? -14 }
        set { d.set(newValue, forKey: "target"); changed() }
    }
    /// True-peak ceiling in dBTP.
    var peakLimit: Double {
        get { d.object(forKey: "peakLimit") as? Double ?? -1 }
        set { d.set(newValue, forKey: "peakLimit"); changed() }
    }
    var autoReset: Bool {
        get { d.object(forKey: "autoReset") as? Bool ?? true }
        set { d.set(newValue, forKey: "autoReset"); changed() }
    }
    /// dBFS (sine peak) that reads 0 VU.
    var vuReference: Double {
        get { d.object(forKey: "vuReference") as? Double ?? -18 }
        set { d.set(newValue, forKey: "vuReference"); changed() }
    }
    var spectrumView: SpectrumView {
        get { SpectrumView(rawValue: d.string(forKey: "spectrumView") ?? "") ?? .sum }
        set { d.set(newValue.rawValue, forKey: "spectrumView"); changed() }
    }
    var spectrumTilt: Double {
        get { d.object(forKey: "spectrumTilt") as? Double ?? 3 }
        set { d.set(newValue, forKey: "spectrumTilt"); changed() }
    }
    var scopeSeconds: Double {
        get { d.object(forKey: "scopeSeconds") as? Double ?? 2 }
        set { d.set(newValue, forKey: "scopeSeconds"); changed() }
    }
    var fps: Double {
        get { d.object(forKey: "fps") as? Double ?? 30 }
        set { d.set(newValue, forKey: "fps"); changed() }
    }
    var showBar: Bool {
        get { d.object(forKey: "showBar") as? Bool ?? true }
        set { d.set(newValue, forKey: "showBar"); changed() }
    }
    // Colours: "live" follows Live's theme, "own" uses Kipimo's.
    var colors: String {
        get { d.string(forKey: "colors") ?? "live" }
        set { d.set(newValue, forKey: "colors"); changed() }
    }
    /// Peak bars: "normal" (calm fall, 1.5 s hold) or "fast".
    var peakRelease: String {
        get { d.string(forKey: "peakRelease") ?? "normal" }
        set { d.set(newValue, forKey: "peakRelease"); changed() }
    }
    /// VU: "lr" (a needle each) or "mid" (one needle).
    var vuChannel: String {
        get { d.string(forKey: "vuChannel") ?? "lr" }
        set { d.set(newValue, forKey: "vuChannel"); changed() }
    }
    /// VU peak light threshold in dBFS; nil = off.
    var vuPeakLight: Double? {
        get { let v = d.object(forKey: "vuPeakLight") as? Double ?? -3; return v > 0 ? nil : v }
        set { d.set(newValue ?? 1, forKey: "vuPeakLight"); changed() }
    }
    /// Spectrum level range: bottom of the scale in dB (−60, −84, −108).
    var spectrumFloor: Double {
        get { d.object(forKey: "spectrumFloor") as? Double ?? -84 }
        set { d.set(newValue, forKey: "spectrumFloor"); changed() }
    }
    var spectrumSpeed: SpectrumSpeed {
        get { SpectrumSpeed(rawValue: d.string(forKey: "spectrumSpeed") ?? "") ?? .normal }
        set { d.set(newValue.rawValue, forKey: "spectrumSpeed"); changed() }
    }
    var spectrumAverage: Bool {
        get { d.object(forKey: "spectrumAverage") as? Bool ?? true }
        set { d.set(newValue, forKey: "spectrumAverage"); changed() }
    }
    /// Spectrum with title, dB and Hz labels (off: the curve fills the whole panel).
    var spectrumScales: Bool {
        get { d.object(forKey: "spectrumScales") as? Bool ?? false }
        set { d.set(newValue, forKey: "spectrumScales"); changed() }
    }
    /// Mark narrow peaks that stand out from their neighbourhood (resonances, ringing notes).
    var spectrumResonances: Bool {
        get { d.object(forKey: "spectrumResonances") as? Bool ?? true }
        set { d.set(newValue, forKey: "spectrumResonances"); changed() }
    }
    /// Spectrogram: analyser frames per column (1 fast … 4 slow).
    var spectrogramStep: Int {
        get { let v = d.integer(forKey: "spectrogramStep"); return v > 0 ? v : 1 }
        set { d.set(newValue, forKey: "spectrogramStep"); changed() }
    }
    var spectrumPeaks: Bool {
        get { d.object(forKey: "spectrumPeaks") as? Bool ?? false }
        set { d.set(newValue, forKey: "spectrumPeaks"); changed() }
    }
    /// Up to 22 kHz, or the full band up to half the sample rate.
    var spectrumFull: Bool {
        get { d.object(forKey: "spectrumFull") as? Bool ?? false }
        set { d.set(newValue, forKey: "spectrumFull"); changed() }
    }
    /// Stereo figure: scaled to the loudest point ("auto") or to 0 dBFS with level guides ("absolute").
    /// Stereo with title, band correlation bars and readings (off: the figure fills the whole panel).
    var stereoMeters: Bool {
        get { d.object(forKey: "stereoMeters") as? Bool ?? false }
        set { d.set(newValue, forKey: "stereoMeters"); changed() }
    }
    /// Correlation meter: which part of the sound it measures: −1 = the whole mix, 0…3 = Low, Mid, High, Air.
    var correlationBand: Int {
        get { d.object(forKey: "correlationBand") as? Int ?? -1 }
        set { d.set(newValue, forKey: "correlationBand"); changed() }
    }
    /// Correlation meter: seconds of history drawn under the bar (0 = no history).
    var correlationHistory: Double {
        get { d.object(forKey: "correlationHistory") as? Double ?? 10 }
        set { d.set(newValue, forKey: "correlationHistory"); changed() }
    }
    /// Stereo figure: "polar" (half circle, mono straight up) or "lissajous" (classic goniometer).
    var stereoView: String {
        get { d.string(forKey: "stereoView") ?? "polar" }
        set { d.set(newValue, forKey: "stereoView"); changed() }
    }
    /// Stereo figure coloured per band (lows, mids, highs, air) instead of one colour.
    var stereoBandColors: Bool {
        get { d.object(forKey: "stereoBandColors") as? Bool ?? true }
        set { d.set(newValue, forKey: "stereoBandColors"); changed() }
    }
    /// Waveform in DJ-style colours: lows, mids and highs drawn over each other.
    var scopeBands: Bool {
        get { d.object(forKey: "scopeBands") as? Bool ?? true }
        set { d.set(newValue, forKey: "scopeBands"); changed() }
    }
    /// How long the stereo figure's glowing trails last: "long", "normal", "short".
    var stereoFade: String {
        get { d.string(forKey: "stereoFade") ?? "normal" }
        set { d.set(newValue, forKey: "stereoFade"); changed() }
    }
    /// Waveform style: "3band" (rekordbox: blue lows, amber mids, white highs), "rgb" (CDJ classic), "single".
    var scopeStyle: String {
        get { d.string(forKey: "scopeStyle") ?? (d.object(forKey: "scopeBands") as? Bool == false ? "single" : "3band") }
        set { d.set(newValue, forKey: "scopeStyle"); changed() }
    }
    /// Waveform grid: "live" (Live's bars and beats via the helper, seconds as fallback), "seconds", "off".
    var scopeGrid: String {
        get { d.string(forKey: "scopeGrid") ?? "live" }
        set { d.set(newValue, forKey: "scopeGrid"); changed() }
    }
    /// Shifts Live's grid later (+) or earlier (−) to line up with what Kipimo hears, in ms.
    var gridOffsetMs: Double {
        get { d.object(forKey: "gridOffsetMs") as? Double ?? 0 }
        set { d.set(newValue, forKey: "gridOffsetMs"); changed() }
    }
    /// Keep nudging the grid offset so the kicks sit on the beat lines.
    var gridFollowKicks: Bool {
        get { d.object(forKey: "gridFollowKicks") as? Bool ?? true }
        set { d.set(newValue, forKey: "gridFollowKicks"); changed() }
    }
    /// Changes the offset without redrawing everything (used several times a second by the kick follower).
    func setGridOffsetQuietly(_ v: Double) { d.set(v, forKey: "gridOffsetMs") }

    /// With Live's plugin delay known, the grid offset is split: Live's plugin delay (read live, changes per set) +
    /// a base (buffers and the rest, learned from the kicks, the same for every set).
    private var gridBaseMs: Double? { d.object(forKey: "gridBaseMs") as? Double }
    func totalGridOffset(liveLatency: Double?) -> Double {
        guard let lat = liveLatency else { return gridOffsetMs }
        if let base = gridBaseMs { return base + lat }
        // First time Live reports its delay: keep today's total, and remember the part that isn't Live's.
        d.set(gridOffsetMs - lat, forKey: "gridBaseMs")
        return gridOffsetMs
    }
    func setTotalGridOffset(_ total: Double, liveLatency: Double?, quietly: Bool = false) {
        if let lat = liveLatency { d.set(total - lat, forKey: "gridBaseMs") }
        if quietly { setGridOffsetQuietly(total) } else { gridOffsetMs = total }
    }
    /// Scope keeps scrolling while Live is stopped (off: it holds its last picture, like a paused DJ waveform).
    var scopeRunsWhenStopped: Bool {
        get { d.object(forKey: "scopeRunsWhenStopped") as? Bool ?? false }
        set { d.set(newValue, forKey: "scopeRunsWhenStopped"); changed() }
    }
    var stereoAbsolute: Bool {
        get { d.object(forKey: "stereoAbsolute") as? Bool ?? false }
        set { d.set(newValue, forKey: "stereoAbsolute"); changed() }
    }
    /// Left-to-right order of the meters in the bar (drag a meter to change it).
    var moduleOrder: [Module] {
        get {
            let saved = (d.stringArray(forKey: "moduleOrder") ?? []).compactMap(Module.init(rawValue:))
            // A meter added in a new version goes right after the one before it in the list (Correlation after Stereo).
            var order = saved
            for m in Module.allCases where !order.contains(m) {
                let all = Module.allCases
                let before = all[..<all.firstIndex(of: m)!].last { order.contains($0) }
                order.insert(m, at: before.map { order.firstIndex(of: $0)! + 1 } ?? order.count)
            }
            return order
        }
        set { d.set(newValue.map(\.rawValue), forKey: "moduleOrder"); changed() }
    }
    /// A width the user dragged a meter to (nil = its natural width; the spectrum and spectrogram then share the rest).
    func moduleWidth(_ m: Module) -> CGFloat? { (d.object(forKey: "width.\(m.rawValue)") as? Double).map { CGFloat($0) } }
    func setModuleWidth(_ m: Module, _ w: CGFloat?) {
        if let w { d.set(Double(w), forKey: "width.\(m.rawValue)") } else { d.removeObject(forKey: "width.\(m.rawValue)") }
        changed()
    }
    /// Meters shown in their own window instead of the bar.
    func isDetached(_ m: Module) -> Bool { (d.stringArray(forKey: "detached") ?? []).contains(m.rawValue) }
    func setDetached(_ m: Module, _ on: Bool) {
        var list = Set(d.stringArray(forKey: "detached") ?? [])
        if on { list.insert(m.rawValue) } else { list.remove(m.rawValue) }
        d.set(Array(list), forKey: "detached"); changed()
    }
    func detachedFrame(_ m: Module) -> NSRect? { d.string(forKey: "frame.\(m.rawValue)").map { NSRectFromString($0) } }
    func setDetachedFrame(_ m: Module, _ r: NSRect) { d.set(NSStringFromRect(r), forKey: "frame.\(m.rawValue)") }

    var floatingFrame: NSRect? {
        get { d.string(forKey: "floatingFrame").map { NSRectFromString($0) } }
        set { d.set(newValue.map { NSStringFromRect($0) }, forKey: "floatingFrame") }
    }
}

/// Kipimo's own colours (warm on charcoal, or ink on paper in light mode), or Live's theme.
struct Theme {
    let bg, panel, grid, text, dim, lineA, lineB, ok, warn, over: NSColor
    /// Text drawn on the bar itself (outside the meter panels).
    var barText: NSColor
    /// Set by the app: take the colours from Live's theme when it can be read.
    static var followLive = true

    static var current: Theme {
        if followLive, let t = LiveTheme.shared.theme { return t }
        return own
    }

    static var own: Theme {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark ? Theme(
            bg: NSColor(srgbRed: 0.075, green: 0.075, blue: 0.082, alpha: 0.97),
            panel: NSColor(srgbRed: 0.105, green: 0.105, blue: 0.115, alpha: 1),
            grid: NSColor(white: 1, alpha: 0.08),
            text: NSColor(srgbRed: 0.93, green: 0.91, blue: 0.87, alpha: 1),
            dim: NSColor(white: 1, alpha: 0.45),
            lineA: NSColor(srgbRed: 0.96, green: 0.66, blue: 0.24, alpha: 1),
            lineB: NSColor(srgbRed: 0.27, green: 0.78, blue: 0.74, alpha: 1),
            ok: NSColor(srgbRed: 0.38, green: 0.82, blue: 0.49, alpha: 1),
            warn: NSColor(srgbRed: 0.97, green: 0.80, blue: 0.30, alpha: 1),
            over: NSColor(srgbRed: 1.0, green: 0.36, blue: 0.31, alpha: 1),
            barText: NSColor(srgbRed: 0.93, green: 0.91, blue: 0.87, alpha: 1))
        : Theme(
            bg: NSColor(srgbRed: 0.96, green: 0.95, blue: 0.93, alpha: 0.98),
            panel: NSColor(srgbRed: 0.99, green: 0.985, blue: 0.97, alpha: 1),
            grid: NSColor(white: 0, alpha: 0.08),
            text: NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1),
            dim: NSColor(white: 0, alpha: 0.5),
            lineA: NSColor(srgbRed: 0.82, green: 0.45, blue: 0.05, alpha: 1),
            lineB: NSColor(srgbRed: 0.05, green: 0.55, blue: 0.52, alpha: 1),
            ok: NSColor(srgbRed: 0.16, green: 0.62, blue: 0.30, alpha: 1),
            warn: NSColor(srgbRed: 0.80, green: 0.58, blue: 0.0, alpha: 1),
            over: NSColor(srgbRed: 0.85, green: 0.18, blue: 0.15, alpha: 1),
            barText: NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1))
    }
}
