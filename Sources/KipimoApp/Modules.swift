import AppKit
import KipimoCore
import QuartzCore

// How the meters are drawn: everything that stays still (panel, grids, scales, labels) is drawn once
// into the view and redrawn only on resize, theme or setting changes. Everything that moves (lines,
// needles, bars, numbers) lives in Core Animation layers that the GPU composites, updated each frame.
// Redrawing it all on the CPU at 30 fps cost ~35 % of a core.

// MARK: - Helpers

extension NSRect {
    func inset(_ d: CGFloat) -> NSRect { insetBy(dx: d, dy: d) }
}

private var fontCache: [String: NSFont] = [:]
func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
    let key = "m\(size)-\(weight.rawValue)"
    if let f = fontCache[key] { return f }
    let f = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    fontCache[key] = f
    return f
}
func sys(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
    let key = "s\(size)-\(weight.rawValue)"
    if let f = fontCache[key] { return f }
    let f = NSFont.systemFont(ofSize: size, weight: weight)
    fontCache[key] = f
    return f
}

/// Static text, drawn into the view (top-left anchor in a flipped view).
func drawText(_ text: String, at p: NSPoint, font: NSFont, color: NSColor, align: NSTextAlignment = .left) {
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    let s = text as NSString
    var at = p
    if align != .left {
        let w = s.size(withAttributes: attrs).width
        at.x -= align == .right ? w : w / 2
    }
    s.draw(at: at, withAttributes: attrs)
}

func num(_ v: Double, _ digits: Int = 1) -> String {
    v.isFinite ? String(format: "%.\(digits)f", v) : "–"
}

func line(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint, _ color: NSColor, _ width: CGFloat = 1, dash: [CGFloat]? = nil) {
    ctx.saveGState()
    ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(width)
    if let dash { ctx.setLineDash(phase: 0, lengths: dash) }
    ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
    ctx.restoreGState()
}

/// Peak display with decay and a short hold, per channel (UI side, so it follows the frame rate).
struct PeakBallistics {
    var shown = -120.0, held = -120.0, heldAt = Date.distantPast
    mutating func update(_ v: Double, dt: Double, fall: Double = 20) {
        let v = v.isFinite ? v : -120
        shown = max(v, shown - fall * dt)
        if v >= held || Date().timeIntervalSince(heldAt) > 1.5 { held = v; heldAt = Date() }
    }
}

/// NSMenuItem with a closure.
final class Item: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, checked: Bool = false, key: String = "", _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        state = checked ? .on : .off
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}

func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
    let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    let m = NSMenu(); items.forEach { m.addItem($0) }
    it.submenu = m
    return it
}

// MARK: - Module base

class ModuleView: NSView {
    let module: Module
    let settings: Settings
    /// The bar it sits in (nil when it has its own window).
    weak var bar: BarView?
    /// Set by the app: open the meter in its own window, or put it back in the bar.
    static var toggleWindow: ((ModuleView) -> Void)?
    private var dragStart: NSPoint?
    private var dragging = false
    var theme = Theme.current
    private var shapes: [String: CAShapeLayer] = [:]
    private var labels: [String: (layer: CATextLayer, text: String)] = [:]
    private var frameCount = 0
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var wantsUpdateLayer: Bool { false }

    init(_ module: Module, settings: Settings) {
        self.module = module
        self.settings = settings
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Width the module would like; 0 = take what's left.
    var preferredWidth: CGFloat { 0 }

    /// False for a module that fills its whole panel (no title row).
    var showsTitle: Bool { true }

    var contentRect: NSRect {
        let r = bounds.inset(3)
        return NSRect(x: r.minX + 8, y: r.minY + 19, width: r.width - 16, height: r.height - 25)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
        // Moving parts stay inside the rounded panel.
        let mask = CAShapeLayer()
        mask.path = CGPath(roundedRect: bounds.inset(3), cornerWidth: 6, cornerHeight: 6, transform: nil)
        layer?.mask = mask
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        labels.values.forEach { $0.layer.contentsScale = scale }
    }

    /// Theme or settings changed: redraw the still parts; layers pick up colours on the next update.
    func restyle() {
        theme = Theme.current
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        theme = Theme.current
        let r = bounds.inset(3)
        theme.panel.setFill(); NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
        if showsTitle { drawText(module.title.uppercased(), at: NSPoint(x: r.minX + 8, y: r.minY + 5), font: sys(9, .semibold), color: theme.dim) }
        drawStatic(ctx, contentRect)
    }

    func drawStatic(_ ctx: CGContext, _ r: NSRect) {}

    /// Per frame. Text changes at most 10 times a second (easier to read, cheaper).
    func update(_ s: Snapshot, dt: Double) {
        frameCount += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateLayers(s, contentRect, dt: dt, textTick: frameCount % max(1, Int(settings.fps / 10)) == 0)
        CATransaction.commit()
    }

    func updateLayers(_ s: Snapshot, _ r: NSRect, dt: Double, textTick: Bool) {}

    /// A shape layer by name, created on first use.
    func shape(_ key: String, path: CGPath?, fill: NSColor? = nil, stroke: NSColor? = nil, width: CGFloat = 1, dash: [CGFloat]? = nil) {
        let l: CAShapeLayer
        if let existing = shapes[key] { l = existing } else {
            l = CAShapeLayer()
            l.lineJoin = .round; l.lineCap = .round
            layer?.addSublayer(l)
            shapes[key] = l
        }
        l.frame = bounds
        l.path = path
        l.fillColor = fill?.cgColor
        l.strokeColor = stroke?.cgColor
        l.lineWidth = width
        l.lineDashPattern = dash?.map { NSNumber(value: Double($0)) }
    }

    func shapeLayer(_ key: String) -> CAShapeLayer? { shapes[key] }

    /// Changes only a shape layer's fill colour (its path stays on the GPU side).
    func recolor(_ key: String, fill: NSColor?) {
        shapes[key]?.fillColor = fill?.cgColor
    }

    /// A text layer by name; re-rendered only when its text or colour changes.
    func label(_ key: String, _ text: String, at p: NSPoint, font: NSFont, color: NSColor, align: NSTextAlignment = .left, width: CGFloat = 140,
               background: NSColor? = nil) {
        let l: CATextLayer
        if let existing = labels[key] { l = existing.layer } else {
            l = CATextLayer()
            l.contentsScale = window?.backingScaleFactor ?? 2
            l.allowsFontSubpixelQuantization = true
            layer?.addSublayer(l)
            labels[key] = (l, "")
        }
        l.font = font
        l.fontSize = font.pointSize
        l.foregroundColor = color.cgColor
        l.alignmentMode = align == .right ? .right : (align == .center ? .center : .left)
        let x = align == .right ? p.x - width : (align == .center ? p.x - width / 2 : p.x)
        let f = NSRect(x: x, y: p.y, width: width, height: ceil(font.ascender - font.descender + 2))
        if l.frame != f { l.frame = f }
        if labels[key]?.text != text { l.string = text; labels[key]?.text = text }
        l.backgroundColor = text.isEmpty ? nil : background?.cgColor
        l.cornerRadius = background == nil ? 0 : 3
    }

    // Dragging: in the bar it moves the meter along the bar; in its own window it moves the window.
    override func mouseDown(with event: NSEvent) { dragStart = event.locationInWindow; dragging = false }
    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        if bar == nil { window?.performDrag(with: event); dragStart = nil; return }
        let p = event.locationInWindow
        if !dragging, hypot(p.x - start.x, p.y - start.y) > 4 { dragging = true; bar?.beginDrag(self, at: start) }
        if dragging { bar?.moveDrag(self, to: p) }
    }
    override func mouseUp(with event: NSEvent) {
        if dragging { bar?.endDrag(self) }
        dragging = false; dragStart = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        addItems(to: m)
        if !m.items.isEmpty { m.addItem(.separator()) }
        m.addItem(Item(bar == nil ? "Put back in the bar" : "Open in its own window") { [weak self] in
            guard let self else { return }; ModuleView.toggleWindow?(self)
        })
        if bar != nil, settings.moduleWidth(module) != nil {
            m.addItem(Item("Reset width") { [weak self] in guard let self else { return }; self.settings.setModuleWidth(self.module, nil) })
        }
        m.addItem(Item("Hide \(module.title)") { [weak self] in guard let self else { return }; self.settings.setShown(self.module, false) })
        return m
    }
    func addItems(to menu: NSMenu) {}
}

// MARK: - Shared scales

/// Peak meter scale: −60…0 dB, stretched toward the top like a mixer meter so the loud end is easy to read.
func peakPosition(_ db: Double) -> Double {
    let v = min(1, max(0, (db + 60) / 60))
    return pow(v, 1.6)
}

func signed(_ v: Double, _ digits: Int = 1) -> String {
    guard v.isFinite else { return "–" }
    let s = String(format: "%.\(digits)f", abs(v))
    return (v >= 0.05 ? "+" : (v <= -0.05 ? "−" : "±")) + s
}

/// Numbers with a real minus sign (narrower and clearer than a hyphen in these fonts).
func dbText(_ v: Double, _ digits: Int = 1) -> String {
    guard v.isFinite else { return "–" }
    let s = String(format: "%.\(digits)f", v)
    return s.replacingOccurrences(of: "-", with: "−")
}

// MARK: - Loudness

/// Four rows, one measurement each, on one shared scale (−42 … 0 dB, LUFS and dBTP line up):
/// Momentary, Short-term, Integrated, True peak. The line above holds LRA, PSR, sample peak and the gap to the target.
final class LoudnessModule: ModuleView {
    var onReset: (() -> Void)?
    private var peak = PeakBallistics()
    private var shownM = -120.0, shownS = -120.0
    override var preferredWidth: CGFloat { 320 }

    static let targets: [(String, Double)] = [
        ("−14 LUFS · Spotify, Tidal, Amazon", -14), ("−13 LUFS · YouTube", -13), ("−16 LUFS · Apple Music", -16),
        ("−23 LUFS · broadcast (EBU R 128)", -23), ("−10 LUFS · loud", -10), ("−9 LUFS · club master", -9),
        ("−8 LUFS · loud club master", -8), ("−6 LUFS · very loud", -6),
    ]
    static let rowNames = ["M", "S", "I", "TP"]
    static let rowHints = ["momentary 0.4 s", "short-term 3 s", "integrated", "true peak"]
    let lo = -42.0, hi = 0.0

    private func rows(_ r: NSRect) -> (track: (Int) -> NSRect, rowH: CGFloat) {
        let top = r.minY + 2, axis: CGFloat = 9
        let rowH = (r.maxY - axis - top) / 4
        let x0 = r.minX + 22, x1 = r.maxX - 66
        return ({ k in
            let h = max(4, min(10, rowH - 4))
            return NSRect(x: x0, y: top + CGFloat(k) * rowH + (rowH - h) / 2, width: x1 - x0, height: h)
        }, rowH)
    }
    private func xFor(_ tr: NSRect, _ db: Double) -> CGFloat {
        tr.minX + tr.width * CGFloat((min(hi, max(lo, db)) - lo) / (hi - lo))
    }

    override func drawStatic(_ ctx: CGContext, _ r: NSRect) {
        let t = theme
        let (track, rowH) = rows(r)
        let small = rowH < 15
        for k in 0..<4 {
            let tr = track(k)
            t.grid.setFill(); NSBezierPath(roundedRect: tr, xRadius: 2, yRadius: 2).fill()
            drawText(Self.rowNames[k], at: NSPoint(x: r.minX, y: tr.midY - 6), font: sys(small ? 9 : 10, .semibold), color: k == 2 ? t.text : t.dim)
            drawText(k == 3 ? "dBTP" : "LUFS", at: NSPoint(x: r.maxX, y: tr.midY - 4), font: sys(7), color: t.dim, align: .right)
            // Target on the loudness rows, ceiling on the true-peak row.
            let mark = k == 3 ? settings.peakLimit : settings.target
            let x = xFor(tr, mark)
            line(ctx, CGPoint(x: x, y: tr.minY - 2), CGPoint(x: x, y: tr.maxY + 2), k == 3 ? t.over : t.ok, 1.2)
        }
        // Shared scale under the rows.
        let tr = track(3)
        for db in stride(from: lo, through: hi, by: 6) {
            let x = xFor(tr, db)
            line(ctx, CGPoint(x: x, y: tr.maxY + 3), CGPoint(x: x, y: tr.maxY + 5), t.dim)
            drawText(db == 0 ? "0" : dbText(db, 0), at: NSPoint(x: x, y: r.maxY - 9), font: mono(7), color: t.dim, align: .center)
        }
    }

    override func updateLayers(_ s: Snapshot, _ r: NSRect, dt: Double, textTick: Bool) {
        let t = theme
        let (track, rowH) = rows(r)
        let fast = settings.peakRelease == "fast"
        peak.update(max(s.truePeak.0, s.truePeak.1), dt: dt, fall: fast ? 60 : 20)
        // Momentary and short-term bars glide a little so they read calmly.
        let glide = 1 - exp(-dt / 0.08)
        shownM = s.momentary.isFinite ? shownM + (s.momentary - shownM) * glide : -120
        shownS = s.shortTerm.isFinite ? shownS + (s.shortTerm - shownS) * glide : -120
        let target = settings.target, limit = settings.peakLimit
        func loudColor(_ v: Double) -> NSColor { v > target + 1 ? t.over : (v >= target - 1 ? t.ok : t.lineA) }
        let values: [(Double, Double?, NSColor)] = [
            (shownM, s.maxMomentary, loudColor(shownM)),
            (shownS, s.maxShortTerm, loudColor(shownS)),
            (s.integrated, nil, loudColor(s.integrated)),
            (peak.shown, s.truePeakMax, peak.shown > limit ? t.over : (peak.shown > limit - 3 ? t.warn : t.lineB)),
        ]
        for (k, v) in values.enumerated() {
            let tr = track(k)
            let x = xFor(tr, v.0)
            shape("bar\(k)", path: v.0 > lo ? CGPath(roundedRect: NSRect(x: tr.minX, y: tr.minY, width: x - tr.minX, height: tr.height),
                                                     cornerWidth: 2, cornerHeight: 2, transform: nil) : nil, fill: v.2)
            // Highest so far (since reset) as a thin tick.
            if let m = v.1, m.isFinite, m > lo {
                let mx = xFor(tr, m)
                shape("max\(k)", path: CGPath(rect: NSRect(x: mx - 0.75, y: tr.minY - 1, width: 1.5, height: tr.height + 2), transform: nil),
                      fill: k == 3 && m > limit ? t.over : t.text.withAlphaComponent(0.8))
            } else { shape("max\(k)", path: nil) }
        }
        if textTick {
            let font = mono(min(12, max(9, rowH - 3)), .medium)
            let nums: [Double] = [s.momentary, s.shortTerm, s.integrated, s.truePeakMax]
            for k in 0..<4 {
                let tr = track(k)
                let v = nums[k]
                let col: NSColor = !v.isFinite ? t.dim : (k == 3 ? (v > limit ? t.over : t.text) : (k == 2 ? loudColor(v) : t.text))
                label("n\(k)", dbText(v), at: NSPoint(x: r.maxX - 20, y: tr.midY - font.pointSize * 0.62), font: font, color: col, align: .right, width: 46)
            }
            let diff = s.integrated - target
            let lra = s.measuredSeconds < 3 ? "–" : num(s.loudnessRange)
            var parts = ["LRA \(lra)", "PSR \(num(s.psr))", "PK \(dbText(s.samplePeakMax))"]
            if s.integrated.isFinite { parts.append("\(signed(diff)) LU vs \(dbText(target, 0))") }
            label("info", parts.joined(separator: "  ·  "), at: NSPoint(x: r.maxX, y: r.minY - 16), font: mono(8),
                  color: s.integrated.isFinite && diff > 1 ? t.over : t.dim, align: .right, width: 240)
        }
    }

    override func addItems(to menu: NSMenu) {
        menu.addItem(Item("Reset loudness", key: "r") { [weak self] in self?.onReset?() })
        menu.addItem(.separator())
        menu.addItem(submenu("Target", Self.targets.map { t in
            Item(t.0, checked: settings.target == t.1) { [weak self] in self?.settings.target = t.1 }
        }))
        menu.addItem(submenu("True-peak ceiling", [-2.0, -1, 0, 1, 2].map { v in
            Item("\(signed(v)) dBTP", checked: settings.peakLimit == v) { [weak self] in self?.settings.peakLimit = v }
        }))
        menu.addItem(submenu("Peak release", [("Normal", "normal"), ("Fast", "fast")].map { (n, v) in
            Item(n, checked: settings.peakRelease == v) { [weak self] in self?.settings.peakRelease = v }
        }))
        menu.addItem(Item("Reset after 3 s of silence", checked: settings.autoReset) { [weak self] in
            guard let self else { return }; self.settings.autoReset.toggle()
        })
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onReset?() } else { super.mouseDown(with: event) }
    }
}

// MARK: - VU

final class VUModule: ModuleView {
    private let span = 0.9
    /// Wide enough that the arc, sized to the bar's height, uses the space: at large heights the needles'
    /// pivot sits just inside the bottom edge, like a real VU meter's window.
    override var preferredWidth: CGFloat {
        let h = settings.barHeight - 37                     // content height
        return max(180, 2 * (h - 24) * CGFloat(sin(span)) + 32)
    }
    private var ledUntil = Date.distantPast

    private func geometry(_ r: NSRect) -> (pivot: CGPoint, radius: CGFloat) {
        let radius = max(20, (r.width - 10) / (2 * CGFloat(sin(span))))
        return (CGPoint(x: r.midX, y: r.minY + 14 + radius), radius)
    }
    private func angle(_ vu: Double) -> Double {
        // The VU scale is linear in voltage.
        let lo = pow(10, -20.0 / 20), hi = pow(10, 3.0 / 20)
        let v = (pow(10, min(3, max(-20, vu)) / 20) - lo) / (hi - lo)
        return -span + 2 * span * v
    }
    private func point(_ pivot: CGPoint, _ a: Double, _ rad: CGFloat) -> CGPoint {
        CGPoint(x: pivot.x + rad * CGFloat(sin(a)), y: pivot.y - rad * CGFloat(cos(a)))
    }

    override func drawStatic(_ ctx: CGContext, _ r: NSRect) {
        let t = theme
        let (pivot, radius) = geometry(r)
        ctx.saveGState()
        ctx.clip(to: r.insetBy(dx: -2, dy: -4))
        ctx.setLineWidth(2)
        ctx.setStrokeColor(t.dim.cgColor)
        ctx.addArc(center: pivot, radius: radius - 4, startAngle: CGFloat(-Double.pi / 2 - span), endAngle: CGFloat(-Double.pi / 2 + angle(0)), clockwise: false)
        ctx.strokePath()
        ctx.setStrokeColor(t.over.cgColor)
        ctx.addArc(center: pivot, radius: radius - 4, startAngle: CGFloat(-Double.pi / 2 + angle(0)), endAngle: CGFloat(-Double.pi / 2 + span), clockwise: false)
        ctx.strokePath()
        // Every dB from −10 up, major marks labelled.
        let labelled: [Double: String] = [-20: "20", -10: "10", -7: "7", -5: "5", -3: "3", 0: "0", 3: "+3"]
        let marks: [Double] = [-20, -15, -10, -9, -8, -7, -6, -5, -4, -3, -2, -1, 0, 1, 2, 3]
        for mark in marks {
            let a = angle(mark)
            let long = labelled[mark] != nil
            line(ctx, point(pivot, a, radius - (long ? 9 : 6)), point(pivot, a, radius - 1), mark > 0 ? t.over : t.dim, long ? 1.2 : 0.8)
            if let text = labelled[mark] {
                let p = point(pivot, a, radius + 1)
                drawText(text, at: NSPoint(x: p.x, y: p.y - 11), font: mono(8), color: mark >= 0 ? t.over : t.dim, align: .center)
            }
        }
        ctx.restoreGState()
        // Needle hub, when the pivot is inside the box.
        if pivot.y < r.maxY - 4 {
            t.dim.setFill(); NSBezierPath(ovalIn: NSRect(x: pivot.x - 4, y: pivot.y - 4, width: 8, height: 8)).fill()
        }
        drawText("0 VU = \(dbText(settings.vuReference, 0)) dBFS", at: NSPoint(x: r.maxX - 12, y: r.minY - 16), font: sys(8), color: t.dim, align: .right)
    }

    override func updateLayers(_ s: Snapshot, _ r: NSRect, dt: Double, textTick: Bool) {
        let t = theme
        let (pivot, radius) = geometry(r)
        let ref = settings.vuReference
        let inner = pivot.y < r.maxY - 4 ? 3 : max(6, pivot.y - r.maxY + 2)  // from the hub, or from the box's bottom edge
        let mid = settings.vuChannel == "mid"
        let needles: [(Int, Double, NSColor)] = mid ? [(0, s.vuMid - ref, t.lineA)] : [(0, s.vu.0 - ref, t.lineA), (1, s.vu.1 - ref, t.lineB)]
        for k in 0..<2 {
            guard k < needles.count else { shape("needle\(k)", path: nil); continue }
            let (_, v, col) = needles[k]
            let p = CGMutablePath()
            let a = angle(v.isFinite ? v : -40)
            p.move(to: point(pivot, a, pivot.y < r.maxY - 4 ? inner : inner / CGFloat(max(0.3, cos(a)))))
            p.addLine(to: point(pivot, a, radius - 2))
            shape("needle\(k)", path: p, stroke: col, width: 1.6)
        }
        if let th = settings.vuPeakLight, max(s.samplePeak.0, s.samplePeak.1) >= th { ledUntil = Date().addingTimeInterval(1) }
        let lit = settings.vuPeakLight != nil && Date() < ledUntil
        shape("led", path: settings.vuPeakLight == nil ? nil : CGPath(ellipseIn: NSRect(x: r.maxX - 7, y: r.minY + 1, width: 6, height: 6), transform: nil),
              fill: lit ? t.over : t.grid)
        if textTick {
            func vu(_ v: Double) -> String { v.isFinite && v > -40 ? signed(v) : "–" }
            let text = mid ? "M \(vu(s.vuMid - ref))" : "L \(vu(s.vu.0 - ref))  R \(vu(s.vu.1 - ref))"
            label("read", text, at: NSPoint(x: r.minX, y: r.maxY - 10), font: mono(8), color: t.dim, width: 110)
        }
    }

    override func addItems(to menu: NSMenu) {
        menu.addItem(submenu("Channel", [("Left and right (a needle each)", "lr"), ("Mid (one needle)", "mid")].map { (n, v) in
            Item(n, checked: settings.vuChannel == v) { [weak self] in self?.settings.vuChannel = v }
        }))
        menu.addItem(submenu("0 VU at", [(-20.0, "film and TV"), (-18, "mixing"), (-14, "streaming"), (-12, "loud master"), (-10, "louder"), (-8, "loudest")].map { (v, n) in
            Item("\(dbText(v, 0)) dBFS · \(n)", checked: settings.vuReference == v) { [weak self] in self?.settings.vuReference = v }
        }))
        menu.addItem(submenu("Peak light", [(-6.0, "−6 dBFS"), (-3, "−3 dBFS"), (0, "0 dBFS (clip)")].map { (v, n) in
            Item(n, checked: settings.vuPeakLight == v) { [weak self] in self?.settings.vuPeakLight = v }
        } + [Item("Off", checked: settings.vuPeakLight == nil) { [weak self] in self?.settings.vuPeakLight = nil }]))
    }
}

// MARK: - Spectrum

final class SpectrumModule: ModuleView {
    private var hover: CGPoint?
    private var tracking: NSTrackingArea?
    private var frequencies: [Double] = []
    private struct Resonance { var index: Int; var glow: Double; var seen: Bool }
    private var glows: [CAGradientLayer] = []
    /// One gradient layer per resonance slot, just above the filled curve.
    private func glowLayer(_ slot: Int) -> CAGradientLayer {
        while glows.count <= slot {
            let g = CAGradientLayer()
            g.startPoint = CGPoint(x: 0, y: 0.5); g.endPoint = CGPoint(x: 1, y: 0.5)
            g.mask = CAShapeLayer()
            g.opacity = 0
            g.actions = ["opacity": NSNull(), "position": NSNull(), "bounds": NSNull(), "colors": NSNull(), "locations": NSNull()]
            if let above = shapeLayer("lineA") { layer?.insertSublayer(g, above: above) } else { layer?.addSublayer(g) }
            glows.append(g)
        }
        return glows[slot]
    }
    private var tracked: [Resonance] = []   // resonances on screen, with how brightly each glows (0…1)
    var floorDB: Double { settings.spectrumFloor }

    /// Peaks at least 5 dB above the average of the third of an octave around them, on the averaged curve
    /// (steady, so a passing hit doesn't count). Strongest four, 30 Hz–16 kHz, kept apart on screen.
    private func findResonances(_ v: [Float], _ f: [Double]) -> [Int] {
        guard v.count == f.count, v.count > 20, let f0 = f.first, let f1 = f.last else { return [] }
        let perOct = Double(v.count - 1) / log2(f1 / f0)
        let w = max(4, Int(perOct / 3))
        var found: [(Int, Float)] = []
        for i in w..<(v.count - w) where f[i] >= 30 && f[i] <= 16_000 && Double(v[i]) > floorDB + 12 {
            var isMax = true
            for j in (i - 3)...(i + 3) where j != i && v[j] > v[i] { isMax = false; break }
            guard isMax else { continue }
            var sum: Float = 0, n: Float = 0
            for j in (i - w)...(i + w) where abs(j - i) > 2 { sum += v[j]; n += 1 }
            let prominence = v[i] - sum / n
            if prominence >= 5 { found.append((i, prominence)) }
        }
        var chosen: [Int] = []
        for (i, _) in found.sorted(by: { $0.1 > $1.1 }) where chosen.count < 4 {
            if chosen.allSatisfy({ abs($0 - i) > Int(perOct / 2) }) { chosen.append(i) }
        }
        return chosen.sorted()
    }

    /// Resonance labels sit at the bottom of the panel, under their bands, leaving the top to the hover readout. They
    /// never overlap: each takes the first of up to three rows (fewer on a short panel), stacking upward, where it clears
    /// its neighbours by its measured width. Brightest first, so a label that is fading out gives way to a current one;
    /// a label with no room is hidden (its band still glows). A dark backing keeps them readable over the filled curve.
    private func layoutResonanceLabels(_ marks: [(slot: Int, cx: CGFloat, text: String, glow: CGFloat)],
                                       _ pr: NSRect, _ color: NSColor, _ backing: NSColor) {
        let font = mono(8, .semibold)
        let rowHeight: CGFloat = 12, gap: CGFloat = 4
        let maxRows = max(1, min(3, Int((pr.height * 0.4) / rowHeight)))
        var rows: [[ClosedRange<CGFloat>]] = Array(repeating: [], count: maxRows)
        for m in marks.sorted(by: { $0.glow != $1.glow ? $0.glow > $1.glow : $0.cx < $1.cx }) {
            let w = ceil((m.text as NSString).size(withAttributes: [.font: font]).width) + 8
            let x = min(max(m.cx, pr.minX + w / 2 + 2), pr.maxX - w / 2 - 2)
            let span = (x - w / 2 - gap / 2)...(x + w / 2 + gap / 2)
            guard let row = rows.indices.first(where: { r in rows[r].allSatisfy { !$0.overlaps(span) } }) else {
                label("res\(m.slot)", "", at: .zero, font: font, color: color); continue
            }
            rows[row].append(span)
            let top = pr.maxY - 3 - CGFloat(row + 1) * rowHeight
            label("res\(m.slot)", m.text, at: NSPoint(x: x, y: top), font: font, color: color.withAlphaComponent(m.glow), align: .center, width: w,
                  background: backing.withAlphaComponent(0.8 * m.glow))
        }
    }

    static func noteName(_ hz: Double) -> String {
        let midi = Int((69 + 12 * log2(hz / 440)).rounded())
        return "\(noteNames[(midi % 12 + 12) % 12])\(midi / 12 - 2)"
    }
    let topDB = 0.0
    static let noteNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let ta = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(ta); tracking = ta
    }
    override func mouseMoved(with event: NSEvent) { hover = convert(event.locationInWindow, from: nil) }
    override func mouseExited(with event: NSEvent) { hover = nil }

    // Leave room on the left for the dB scale.
    /// Default: the curve fills the whole panel. With scales on: title, dB and Hz labels around a smaller plot.
    private var filled: Bool { !settings.spectrumScales }
    override var showsTitle: Bool { !filled }
    override var contentRect: NSRect { filled ? bounds.inset(3) : super.contentRect }
    private func plot(_ r: NSRect) -> NSRect {
        filled ? r : NSRect(x: r.minX + 20, y: r.minY, width: r.width - 20, height: r.height - 10)
    }

    private func mapping(_ r: NSRect) -> ((Double) -> CGFloat, (Float) -> CGFloat)? {
        guard let f0 = frequencies.first, let f1 = frequencies.last, f1 > f0 else { return nil }
        let lf0 = log2(f0), lf1 = log2(f1)
        let floorDB = self.floorDB, topDB = self.topDB
        return ({ hz in r.minX + r.width * CGFloat((log2(hz) - lf0) / (lf1 - lf0)) },
                { db in r.minY + r.height * CGFloat((topDB - min(topDB, max(floorDB, Double(db)))) / (topDB - floorDB)) })
    }

    override func drawStatic(_ ctx: CGContext, _ r: NSRect) {
        let t = theme
        let pr = plot(r)
        guard let (x, y) = mapping(pr), let top = frequencies.last, let bottom = frequencies.first else { return }
        // Minor lines at 2…9 of each decade, major at 10, 100, 1k, 10k.
        for decade in [10.0, 100, 1000, 10000] {
            for m in 1...9 {
                let hz = decade * Double(m)
                guard hz >= bottom, hz <= top else { continue }
                line(ctx, CGPoint(x: x(hz), y: pr.minY), CGPoint(x: x(hz), y: pr.maxY), m == 1 ? t.grid : t.grid.withAlphaComponent(t.grid.alphaComponent * 0.5))
            }
        }
        let view = settings.spectrumView
        let names: [String] = view == .sum ? [] : (view == .leftRight ? ["L", "R"] : ["M", "S"])
        if filled {
            for db in stride(from: -12.0, through: floorDB + 1, by: floorDB < -90 ? -24 : -12) {
                line(ctx, CGPoint(x: pr.minX, y: y(Float(db))), CGPoint(x: pr.maxX, y: y(Float(db))), t.grid)
            }
            // Only a small key when two lines are shown.
            var lx = pr.maxX - 6
            for (k, n) in names.enumerated().reversed() {
                drawText(n, at: NSPoint(x: lx, y: pr.minY + 3), font: sys(9, .bold), color: k == 0 ? t.lineA : t.lineB, align: .right)
                lx -= 12
            }
            return
        }
        for (hz, text) in [(20.0, "20"), (50, "50"), (100, "100"), (200, "200"), (500, "500"), (1000, "1k"), (2000, "2k"), (5000, "5k"), (10000, "10k"), (20000, "20k")] where hz <= top && hz >= bottom {
            drawText(text, at: NSPoint(x: x(hz), y: pr.maxY), font: mono(7), color: t.dim, align: .center)
        }
        let step = floorDB < -90 ? 24.0 : 12
        for db in stride(from: -step, through: floorDB + 1, by: -step) {
            line(ctx, CGPoint(x: pr.minX, y: y(Float(db))), CGPoint(x: pr.maxX, y: y(Float(db))), t.grid)
            drawText(dbText(db, 0), at: NSPoint(x: pr.minX - 2, y: y(Float(db)) - 5), font: mono(7), color: t.dim, align: .right)
        }
        drawText("0", at: NSPoint(x: pr.minX - 2, y: pr.minY - 3), font: mono(7), color: t.dim, align: .right)
        var lx = r.maxX
        for (k, n) in names.enumerated().reversed() {
            drawText(n, at: NSPoint(x: lx, y: r.minY - 16), font: sys(9, .bold), color: k == 0 ? t.lineA : t.lineB, align: .right)
            lx -= 14
        }
        var info = [view.rawValue]
        if settings.spectrumTilt != 0 { info.append("tilt \(num(settings.spectrumTilt))") }
        if settings.spectrumSpeed != .normal { info.append(settings.spectrumSpeed.rawValue) }
        drawText(info.joined(separator: " · "), at: NSPoint(x: r.maxX - (names.isEmpty ? 0 : 34), y: r.minY - 16), font: sys(9), color: t.dim, align: .right)
    }

    override func updateLayers(_ s: Snapshot, _ r: NSRect, dt: Double, textTick: Bool) {
        let t = theme
        if frequencies != s.spectrumFrequencies { frequencies = s.spectrumFrequencies; needsDisplay = true }
        let pr = plot(r)
        guard let (x, y) = mapping(pr) else { return }
        let f = frequencies
        func path(_ v: [Float]) -> CGMutablePath? {
            guard v.count == f.count else { return nil }
            let p = CGMutablePath()
            for (i, db) in v.enumerated() {
                let pt = CGPoint(x: x(f[i]), y: y(db))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            return p
        }
        // Solid fill under line A, then the resonance bands cut darker through it, then the other lines on top.
        if let p = path(s.spectrumA) {
            let fill = p.mutableCopy()!
            fill.addLine(to: CGPoint(x: pr.maxX, y: pr.maxY)); fill.addLine(to: CGPoint(x: pr.minX, y: pr.maxY)); fill.closeSubpath()
            shape("fillA", path: fill, fill: t.lineA.withAlphaComponent(0.92))
            shape("lineA", path: p, stroke: t.lineA.blended(withFraction: 0.35, of: .white) ?? t.lineA, width: 1.2)
        }

        // Resonances: the stretch of the filled curve under each one glows pale yellow, fading in when it appears
        // and out over about 1.5 s after it passes. Tracked by position, so a resonance that drifts a little stays one.
        if settings.spectrumResonances, s.spectrumAverage.count == f.count {
            if textTick {
                let found = findResonances(s.spectrumAverage, f)
                for k in tracked.indices { tracked[k].seen = false }
                for i in found {
                    if let j = tracked.firstIndex(where: { abs($0.index - i) <= 4 }) { tracked[j].index = i; tracked[j].seen = true }
                    else if tracked.count < 6 { tracked.append(Resonance(index: i, glow: 0, seen: true)) }
                }
            }
            for k in tracked.indices {
                tracked[k].glow = tracked[k].seen ? min(1, tracked[k].glow + dt / 0.15) : tracked[k].glow - dt / 1.5
            }
            tracked.removeAll { $0.glow <= 0 }
            let glowColor = t.warn.blended(withFraction: 0.65, of: .white) ?? .white
            let avg = s.spectrumAverage, cur = s.spectrumA
            var marks: [(slot: Int, cx: CGFloat, text: String, glow: CGFloat)] = []
            let order = tracked.indices.sorted { tracked[$0].index < tracked[$1].index }
            for slot in 0..<6 {
                let key = "resCut\(slot)"
                guard slot < order.count, cur.count == f.count else {
                    shape(key, path: nil); glowLayer(slot).opacity = 0
                    label("res\(slot)", "", at: .zero, font: mono(8), color: t.text); continue
                }
                let r0 = tracked[order[slot]]
                let i = r0.index, g = CGFloat(r0.glow)
                var jl = i, jr = i
                while jl > 0 && avg[jl - 1] > avg[i] - 3 && i - jl < 12 { jl -= 1 }
                while jr < avg.count - 1 && avg[jr + 1] > avg[i] - 3 && jr - i < 12 { jr += 1 }
                // At least ±5 points (about 1/7 octave) so narrow notes still read as a band.
                jl = max(0, min(jl, i - 5)); jr = min(avg.count - 1, max(jr, i + 5))
                let cx = x(f[i]), x0 = x(f[jl]), x1 = x(f[jr])
                let cut = CGMutablePath()
                cut.move(to: CGPoint(x: x0, y: pr.maxY))
                for j in jl...jr { cut.addLine(to: CGPoint(x: x(f[j]), y: y(cur[j]))) }
                cut.addLine(to: CGPoint(x: x1, y: pr.maxY)); cut.closeSubpath()
                // Soft sideways: a horizontal gradient (clear → glow → clear), wider than the band, shaped by the curve.
                shape(key, path: nil)
                let feather = (x1 - x0) * 0.6
                let gl = glowLayer(slot)
                let box = CGRect(x: x0 - feather, y: pr.minY, width: x1 - x0 + 2 * feather, height: pr.height)
                gl.frame = box
                gl.colors = [glowColor.withAlphaComponent(0).cgColor, glowColor.withAlphaComponent(0.55).cgColor,
                             glowColor.cgColor, glowColor.withAlphaComponent(0.55).cgColor, glowColor.withAlphaComponent(0).cgColor]
                gl.locations = [0, 0.3, 0.5, 0.7, 1]
                gl.opacity = Float(0.95 * g)
                let wide = CGMutablePath()
                let jl2 = max(0, jl - (jr - jl) * 6 / 10), jr2 = min(cur.count - 1, jr + (jr - jl) * 6 / 10)
                wide.move(to: CGPoint(x: x(f[jl2]), y: pr.maxY))
                for j in jl2...jr2 { wide.addLine(to: CGPoint(x: x(f[j]), y: y(cur[j]))) }
                wide.addLine(to: CGPoint(x: x(f[jr2]), y: pr.maxY)); wide.closeSubpath()
                var shift = CGAffineTransform(translationX: -box.minX, y: -box.minY)
                (gl.mask as? CAShapeLayer)?.path = wide.copy(using: &shift)
                let hz = f[i]
                let text = "\(hz >= 1000 ? String(format: "%.1fk", hz / 1000) : String(format: "%.0f", hz)) \(Self.noteName(hz))"
                marks.append((slot, cx, text, g))
            }
            layoutResonanceLabels(marks, pr, glowColor, t.panel)
        } else {
            tracked = []
            for slot in 0..<6 { shape("resCut\(slot)", path: nil); glowLayer(slot).opacity = 0; label("res\(slot)", "", at: .zero, font: mono(8), color: t.text) }
        }
        shape("lineB", path: path(s.spectrumB), stroke: t.lineB, width: 1.3)
        shape("avg", path: settings.spectrumAverage ? path(s.spectrumAverage) : nil, stroke: t.text.withAlphaComponent(0.6), width: 1)
        shape("hold", path: settings.spectrumPeaks ? path(s.spectrumHold) : nil, stroke: t.text.withAlphaComponent(0.5), width: 0.8, dash: [2, 2])

        // Hover readout: frequency, note with cents (C3 = middle C, like Live), level.
        if let h = hover, pr.contains(h), s.spectrumA.count == f.count, let f0 = f.first, let f1 = f.last {
            let lf0 = log2(f0), lf1 = log2(f1)
            let hz = pow(2, lf0 + Double((h.x - pr.minX) / pr.width) * (lf1 - lf0))
            let i = min(f.count - 1, max(0, Int((log2(hz) - lf0) / (lf1 - lf0) * Double(f.count - 1) + 0.5)))
            let exact = 69 + 12 * log2(hz / 440)
            let midi = Int(exact.rounded())
            let cents = Int(((exact - Double(midi)) * 100).rounded())
            let note = "\(Self.noteNames[(midi % 12 + 12) % 12])\(midi / 12 - 2)\(cents == 0 ? "" : (cents > 0 ? " +\(cents)" : " −\(-cents)"))"
            let cursor = CGMutablePath(); cursor.move(to: CGPoint(x: h.x, y: pr.minY)); cursor.addLine(to: CGPoint(x: h.x, y: pr.maxY))
            shape("cursor", path: cursor, stroke: t.dim)
            var level = "\(dbText(Double(s.spectrumA[i]))) dB"
            if settings.spectrumPeaks, s.spectrumHold.count == f.count { level += " (peak \(dbText(Double(s.spectrumHold[i]))))" }
            let text = "\(hz >= 1000 ? String(format: "%.2f kHz", hz / 1000) : String(format: "%.0f Hz", hz)) · \(note) · \(level)"
            label("hover", text, at: NSPoint(x: min(max(h.x, pr.minX + 110), pr.maxX - 110), y: pr.minY + (filled ? 3 : 0)), font: mono(9), color: t.text, align: .center, width: 220,
                  background: t.panel.withAlphaComponent(0.8))
        } else {
            shape("cursor", path: nil)
            label("hover", "", at: .zero, font: mono(9), color: t.text)
        }
    }

    override func addItems(to menu: NSMenu) {
        menu.addItem(submenu("Show", SpectrumView.allCases.map { v in
            Item(v == .sum ? "L+R (mono sum)" : (v == .leftRight ? "Left and right" : "Mid and side"), checked: settings.spectrumView == v) { [weak self] in
                self?.settings.spectrumView = v
            }
        }))
        menu.addItem(submenu("Speed", [(SpectrumSpeed.slow, "Slow (averaged, about 1.5 s)"), (.normal, "Normal"), (.fast, "Fast (every hit)")].map { (v, n) in
            Item(n, checked: settings.spectrumSpeed == v) { [weak self] in self?.settings.spectrumSpeed = v }
        }))
        menu.addItem(submenu("Range", [(-60.0, "Narrow (0 to −60 dB)"), (-84, "Normal (0 to −84 dB)"), (-108, "Wide (0 to −108 dB)")].map { (v, n) in
            Item(n, checked: settings.spectrumFloor == v) { [weak self] in self?.settings.spectrumFloor = v }
        }))
        menu.addItem(submenu("Up to", [(false, "22 kHz"), (true, "Full (half the sample rate)")].map { (v, n) in
            Item(n, checked: settings.spectrumFull == v) { [weak self] in self?.settings.spectrumFull = v }
        }))
        menu.addItem(submenu("Tilt", [0.0, 3, 4.5].map { v in
            Item(v == 0 ? "Flat" : "\(num(v)) dB per octave", checked: settings.spectrumTilt == v) { [weak self] in self?.settings.spectrumTilt = v }
        }))
        menu.addItem(Item("Show scales and labels", checked: settings.spectrumScales) { [weak self] in self?.settings.spectrumScales.toggle() })
        menu.addItem(.separator())
        menu.addItem(Item("Highlight resonances", checked: settings.spectrumResonances) { [weak self] in self?.settings.spectrumResonances.toggle() })
        menu.addItem(Item("Average line", checked: settings.spectrumAverage) { [weak self] in self?.settings.spectrumAverage.toggle() })
        menu.addItem(Item("Peak line (holds 2 s)", checked: settings.spectrumPeaks) { [weak self] in self?.settings.spectrumPeaks.toggle() })
    }
}

// MARK: - Stereo

/// Band colours shared by the stereo figure and the waveform: lows, mids, highs (and air for the stereo figure).
func bandColors(_ t: Theme) -> [NSColor] {
    [t.lineB, t.lineA, t.text, t.warn]
}

final class StereoModule: ModuleView {
    /// Default: the figure fills the panel. With meters on: title, band correlation bars and readings beside it.
    private var filled: Bool { !settings.stereoMeters }
    override var showsTitle: Bool { !filled }
    override var contentRect: NSRect { filled ? bounds.inset(3) : super.contentRect }
    override var preferredWidth: CGFloat { filled ? 200 : 300 }
    static let rows = ["Low", "Mid", "High", "Air", "All"]
    private let image = CALayer()
    private var glow: [UInt8] = []
    private var bw = 0, bh = 0

    override init(_ module: Module, settings: Settings) {
        super.init(module, settings: settings)
        image.contentsGravity = .resize
        layer?.addSublayer(image)
    }
    required init?(coder: NSCoder) { fatalError() }
    private var polar: Bool { settings.stereoView == "polar" }

    private func boxes(_ r: NSRect) -> (scope: NSRect, barsX: CGFloat, rowH: CGFloat) {
        if filled { return (r, r.maxX, 0) }
        let side = min(r.height * (polar ? 1.6 : 1), r.width * 0.42)
        return (NSRect(x: r.minX, y: r.minY, width: side, height: r.height), r.minX + side + 10, max(9, (r.height - 11) / 5))
    }
    private func track(_ r: NSRect, _ b: Int) -> NSRect {
        let (_, bx, rowH) = boxes(r)
        return NSRect(x: bx + 30, y: r.minY + CGFloat(b) * rowH + rowH / 2 - 2.5, width: r.maxX - bx - 30 - 36, height: 5)
    }
    /// Polar: origin at the bottom centre, radius to the top. Lissajous: centre and half the shorter side.
    private func geometry(_ box: NSRect) -> (origin: CGPoint, radius: CGFloat) {
        if polar {
            let rad = min(box.width / 2 - 4, box.height - 6)
            return (CGPoint(x: box.midX, y: box.minY + (box.height + rad) / 2), rad)
        }
        return (CGPoint(x: box.midX, y: box.midY), min(box.width, box.height) / 2 * 0.95)
    }
    /// Polar distance: lifted (log) so quiet detail shows; 0 dB at the rim, −48 dB at the centre.
    private func lifted(_ amp: Float) -> CGFloat { amp > 0 ? CGFloat(max(0, 1 + 20 * log10(amp) / 48)) : 0 }

    override func drawStatic(_ ctx: CGContext, _ r: NSRect) {
        let t = theme
        let (box, bx, rowH) = boxes(r)
        let (o, rad) = geometry(box)
        ctx.saveGState(); ctx.setStrokeColor(t.grid.cgColor); ctx.setLineWidth(1)
        if polar {
            ctx.addArc(center: o, radius: rad, startAngle: .pi, endAngle: 0, clockwise: false); ctx.strokePath()
            line(ctx, CGPoint(x: o.x - rad, y: o.y), CGPoint(x: o.x + rad, y: o.y), t.grid)
            line(ctx, o, CGPoint(x: o.x, y: o.y - rad), t.grid)
            let d = rad * 0.7071
            line(ctx, o, CGPoint(x: o.x - d, y: o.y - d), t.grid, 1, dash: [2, 3])
            line(ctx, o, CGPoint(x: o.x + d, y: o.y - d), t.grid, 1, dash: [2, 3])
            drawText("L", at: NSPoint(x: o.x - d - 2, y: o.y - d - 10), font: sys(8), color: t.dim, align: .right)
            drawText("R", at: NSPoint(x: o.x + d + 2, y: o.y - d - 10), font: sys(8), color: t.dim)
            if settings.stereoAbsolute {
                for (db, text) in [(-6.0, "−6"), (-12, "−12"), (-24, "−24")] {
                    let rr = rad * CGFloat(1 + db / 48)
                    ctx.addArc(center: o, radius: rr, startAngle: .pi, endAngle: 0, clockwise: false); ctx.strokePath()
                    drawText(text, at: NSPoint(x: o.x + rr - 1, y: o.y - 8), font: mono(6), color: t.dim, align: .right)
                }
            }
        } else {
            let c = o, half = rad / 0.95
            line(ctx, CGPoint(x: c.x, y: box.minY), CGPoint(x: c.x, y: box.maxY), t.grid)
            line(ctx, CGPoint(x: box.minX, y: c.y), CGPoint(x: box.maxX, y: c.y), t.grid)
            line(ctx, CGPoint(x: c.x - half, y: c.y - half), CGPoint(x: c.x + half, y: c.y + half), t.grid, 1, dash: [2, 3])
            line(ctx, CGPoint(x: c.x + half, y: c.y - half), CGPoint(x: c.x - half, y: c.y + half), t.grid, 1, dash: [2, 3])
            drawText("L", at: NSPoint(x: c.x - half + 1, y: c.y - half), font: sys(8), color: t.dim)
            drawText("R", at: NSPoint(x: c.x + half - 1, y: c.y - half), font: sys(8), color: t.dim, align: .right)
            if settings.stereoAbsolute {
                for (db, text) in [(-6.0, "−6"), (-12, "−12"), (-24, "−24")] {
                    let rr = rad * CGFloat(pow(10, db / 20))
                    ctx.strokeEllipse(in: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2))
                    if rr > 8 { drawText(text, at: NSPoint(x: c.x + 2, y: c.y - rr), font: mono(6), color: t.dim) }
                }
            }
        }
        ctx.restoreGState()
        if settings.stereoBandColors && filled {
            // Small key in the corner.
            let cols = bandColors(t)
            for (k, n) in ["Lo", "Mid", "Hi", "Air"].enumerated() {
                drawText(n, at: NSPoint(x: r.minX + 3, y: r.minY + 2 + CGFloat(k) * 9), font: sys(7, .semibold), color: cols[k])
            }
        }
        guard !filled else { return }
        for b in 0..<5 {
            let y = r.minY + CGFloat(b) * rowH + rowH / 2 - 6
            let col = b < 4 && settings.stereoBandColors ? bandColors(t)[b] : (b == 4 ? t.text : t.dim)
            drawText(Self.rows[b], at: NSPoint(x: bx, y: y), font: sys(9, b == 4 ? .semibold : .regular), color: col)
            let tr = track(r, b)
            t.grid.setFill(); NSBezierPath(roundedRect: tr, xRadius: 2, yRadius: 2).fill()
            line(ctx, CGPoint(x: tr.midX, y: tr.minY - 2), CGPoint(x: tr.midX, y: tr.maxY + 2), t.dim)
            if b == 0 {
                for (fx, text) in [(0.0, "−1"), (0.5, "0"), (1.0, "+1")] {
                    drawText(text, at: NSPoint(x: tr.minX + tr.width * CGFloat(fx), y: r.minY - 16), font: mono(7), color: t.dim, align: .center)
                }
            }
        }
    }

    override func updateLayers(_ s: Snapshot, _ r: NSRect, dt: Double, textTick: Bool) {
        let t = theme
        let (box, _, _) = boxes(r)
        let (o, rad) = geometry(box)
        let series: [[SIMD2<Float>]] = settings.stereoBandColors && s.bandScope.count == 4 ? s.bandScope : [s.vectorscope]
        let colors: [NSColor] = series.count == 4 ? bandColors(t) : [t.lineB]
        // Auto: scale to the loudest point of all series; absolute: 0 dBFS at the rim.
        var peak: Float = 1e-4
        if !settings.stereoAbsolute {
            for pts in series { for v in pts { peak = max(peak, abs(v.x + v.y) * 0.7071, abs(v.y - v.x) * 0.7071) } }
        }
        let norm: Float = settings.stereoAbsolute ? 1 : 1 / min(1.41421, peak * 1.05)
        // Phosphor: dots are added into a bitmap that fades a little every frame, so movement leaves glowing trails.
        let scale = window?.backingScaleFactor ?? 2
        let W = max(1, Int(box.width * scale)), H = max(1, Int(box.height * scale))
        if W != bw || H != bh { bw = W; bh = H; glow = [UInt8](repeating: 0, count: W * H * 4) }
        if image.frame != box { image.frame = box }
        let fade = UInt16(settings.stereoFade == "long" ? 232 : (settings.stereoFade == "short" ? 170 : 205))
        let rgb: [(UInt16, UInt16, UInt16)] = colors.map { c in
            let s = c.usingColorSpace(.sRGB) ?? c
            return (UInt16(s.redComponent * 255), UInt16(s.greenComponent * 255), UInt16(s.blueComponent * 255))
        }
        let strength: UInt16 = series.count == 4 ? 120 : 150   // how much one dot adds (of 255)
        let polarView = polar, absolute = settings.stereoAbsolute
        glow.withUnsafeMutableBufferPointer { px in
            for i in 0..<px.count { px[i] = UInt8((UInt16(px[i]) * fade) >> 8) }
            for (k, pts) in series.enumerated() {
                let (cr, cg, cb) = rgb[k]
                let ar = cr * strength / 255, ag = cg * strength / 255, ab = cb * strength / 255
                for v in pts {
                    var m = (v.x + v.y) * 0.7071 * norm, sd = (v.y - v.x) * 0.7071 * norm
                    let pt: CGPoint
                    if polarView {
                        if m < 0 { m = -m; sd = -sd }   // fold into the upper half
                        let amp = (m * m + sd * sd).squareRoot()
                        guard amp > 1e-5 else { continue }
                        let rho = rad * lifted(amp)
                        let phi = CGFloat(atan2(sd, m))
                        pt = CGPoint(x: o.x + rho * sin(phi), y: o.y - rho * cos(phi))
                    } else {
                        let sc = rad / (absolute ? 1.41421 : 1)
                        pt = CGPoint(x: o.x + CGFloat(sd) * sc, y: o.y - CGFloat(m) * sc)
                    }
                    let x0 = Int((pt.x - box.minX) * scale), y0 = Int((pt.y - box.minY) * scale)
                    for dy in 0..<2 {
                        let y = y0 + dy
                        guard y >= 0, y < H else { continue }
                        for dx in 0..<2 {
                            let x = x0 + dx
                            guard x >= 0, x < W else { continue }
                            let i = (y * W + x) * 4   // memory order B, G, R, A
                            px[i] = UInt8(min(255, UInt16(px[i]) + ab))
                            px[i + 1] = UInt8(min(255, UInt16(px[i + 1]) + ag))
                            px[i + 2] = UInt8(min(255, UInt16(px[i + 2]) + ar))
                            px[i + 3] = UInt8(min(255, UInt16(px[i + 3]) + strength))
                        }
                    }
                }
            }
        }
        let data = glow.withUnsafeBufferPointer { Data(buffer: $0) }
        if let provider = CGDataProvider(data: data as CFData),
           let img = CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: W * 4,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                             provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            image.contents = img
        }

        if filled {
            for b in 0..<5 { shape("band\(b)", path: nil); label("v\(b)", "", at: .zero, font: mono(9), color: t.text) }
            label("info", "", at: .zero, font: sys(8), color: t.dim)
            return
        }
        let maxE = max(1e-9, s.bandEnergy.max() ?? 0)
        let values = s.bandCorrelation + [s.correlation]
        for b in 0..<5 {
            let tr = track(r, b)
            let silent = b < 4 && s.bandEnergy[b] < maxE * 1e-4
            let v = CGFloat(min(1, max(-1, values[b])))
            let col = silent ? t.dim : (v < 0 ? t.over : (v < 0.3 ? t.warn : t.ok))
            let end = tr.midX + v * tr.width / 2
            let p = CGMutablePath()
            p.addRect(NSRect(x: min(tr.midX, end), y: tr.minY, width: abs(end - tr.midX), height: tr.height))
            p.addEllipse(in: NSRect(x: end - 3.5, y: tr.midY - 3.5, width: 7, height: 7))
            shape("band\(b)", path: p, fill: col)
            if textTick {
                label("v\(b)", silent ? "–" : String(format: "%+.2f", values[b]).replacingOccurrences(of: "-", with: "−"),
                      at: NSPoint(x: r.maxX, y: tr.midY - 6), font: mono(9), color: silent ? t.dim : (values[b] < 0 ? t.over : t.text), align: .right, width: 30)
            }
        }
        if textTick {
            let (_, bx, _) = boxes(r)
            let bal = s.balance
            let balText = !bal.isFinite ? (bal > 0 ? "right only" : "left only") : abs(bal) < 0.05 ? "centred" : "\(num(abs(bal))) dB \(bal > 0 ? "R" : "L")"
            label("info", "width \(Int((s.width * 100).rounded()))% · balance \(balText)", at: NSPoint(x: bx, y: r.maxY - 10), font: sys(8),
                  color: abs(bal) >= 1.5 ? t.over : t.dim, width: 200)
        }
    }

    override func addItems(to menu: NSMenu) {
        menu.addItem(submenu("View", [("polar", "Polar (half circle, mono straight up)"), ("lissajous", "Lissajous (classic goniometer)")].map { (v, n) in
            Item(n, checked: settings.stereoView == v) { [weak self] in self?.settings.stereoView = v }
        }))
        menu.addItem(Item("Colour by band (lows, mids, highs, air)", checked: settings.stereoBandColors) { [weak self] in self?.settings.stereoBandColors.toggle() })
        menu.addItem(submenu("Trails", [("long", "Long"), ("normal", "Normal"), ("short", "Short")].map { (v, n) in
            Item(n, checked: settings.stereoFade == v) { [weak self] in self?.settings.stereoFade = v }
        }))
        menu.addItem(submenu("Scale", [(false, "Auto (fit the loudest point)"), (true, "Absolute (0 dBFS at the rim, level rings)")].map { (v, n) in
            Item(n, checked: settings.stereoAbsolute == v) { [weak self] in self?.settings.stereoAbsolute = v }
        }))
        menu.addItem(.separator())
        menu.addItem(Item("Show band meters and readings", checked: settings.stereoMeters) { [weak self] in self?.settings.stereoMeters.toggle() })
    }
}

enum StereoMeterNames { static let bands = ["Low", "Mid", "High", "Air"] }

// MARK: - Scope

/// Waveform, newest at the right, in the styles DJs know:
/// - 3-band (default, like rekordbox and current CDJs): lows blue at the back, mids amber, highs white in front,
///   each band's level as its own envelope, so kicks and bass read as wide blue, snares and hats as white spikes.
/// - RGB (classic CDJ): one envelope, coloured per moment by the mix of lows (red), mids (green), highs (blue).
/// - Single: one colour from the theme.
/// Heights are gently compressed (power 0.75) so quieter parts stay visible, as DJ waveforms do.
final class ScopeModule: ModuleView {
    override var preferredWidth: CGFloat { 280 }
    static let lengths: [Double] = [0.1, 0.5, 1, 2, 4, 8]
    /// Where the kicks land relative to the grid's beat lines (ms, + = after the line), when that's clear.
    private(set) var kickOffsetMs: Double?
    private var kickTick = 0
    private var delays: [Double] = []     // recent total-delay readings (offset + kick position), ms
    private var lastSound = Date.distantPast

    /// Hold the picture: Live stopped (helper connected), or, without the helper, a second of silence.
    private func shouldFreeze(_ s: Snapshot) -> Bool {
        guard !settings.scopeRunsWhenStopped else { return false }
        let tail = s.scopeMax.suffix(64), tailMin = s.scopeMin.suffix(64)
        if (tail.max() ?? 0) > 1e-4 || (tailMin.min() ?? 0) < -1e-4 { lastSound = Date() }
        if let st = LiveSync.shared.now() { return !st.playing }
        return Date().timeIntervalSince(lastSound) > 1
    }
    /// The grid offset in use now (Live's plugin delay + learned base, or the learned total when Live doesn't say).
    private var offsetNow: Double { settings.totalGridOffset(liveLatency: LiveSync.shared.latencyMs) }
    private func setOffset(_ v: Double, quietly: Bool = false) {
        settings.setTotalGridOffset(v, liveLatency: LiveSync.shared.latencyMs, quietly: quietly)
    }
    private var drifting = false          // kicks move against Live's grid

    /// Finds kick onsets in the visible low band and takes the average of where they fall between beat lines
    /// (a circular mean, so −10 ms and +490 ms at 120 BPM count as close). Only reported when they agree.
    private func measureKicks(_ s: Snapshot, beatNow: Double, beatSec: Double) {
        kickTick += 1
        guard kickTick % 10 == 0 else { return }
        let lowBand = s.scopeLow, n = lowBand.count
        guard n > 100 else { kickOffsetMs = nil; return }
        let col = s.scopeColumnSeconds
        let peak = lowBand.max() ?? 0
        guard peak > 0.02 else { kickOffsetMs = nil; return }
        let gap = Int(0.03 / col)          // the low band must have been quiet for 30 ms before
        var sx = 0.0, sy = 0.0, count = 0
        var k = gap
        while k < n {
            if lowBand[k] > peak * 0.5 {
                var quiet = true
                for j in max(0, k - gap)..<(k - gap / 3) where lowBand[j] > peak * 0.25 { quiet = false; break }
                if quiet {
                    // Onset: walk back to where it first rose above 15 % of the peak.
                    var o = k
                    while o > 0 && lowBand[o - 1] > peak * 0.15 { o -= 1 }
                    let ago = Double(n - 1 - o) * col
                    let phase = (beatNow - ago / beatSec).truncatingRemainder(dividingBy: 1)
                    sx += cos(2 * .pi * phase); sy += sin(2 * .pi * phase); count += 1
                    k += Int(0.15 / col)       // skip past this kick
                    continue
                }
            }
            k += 1
        }
        let rLen = count > 0 ? (sx * sx + sy * sy).squareRoot() / Double(count) : 0
        if LiveSync.shared.isLogging, count < 3 || rLen <= 0.7 {
            let mean = atan2(sy, sx) / (2 * .pi) * beatSec * 1000
            LiveSync.shared.log(String(format: "kicks unclear (n=%d, R=%.2f, mean %.0f ms, peak %.3f) offset=%.0f", count, rLen, mean, peak, offsetNow))
        }
        guard count >= 3 else { kickOffsetMs = nil; return }
        guard rLen > 0.7 else { kickOffsetMs = nil; return }
        let mean = atan2(sy, sx) / (2 * .pi)   // −0.5 … 0.5 beats
        kickOffsetMs = mean * beatSec * 1000
        // Follow, carefully. The total delay (offset + where the kicks land) should be the same reading after reading
        // when the music sits on Live's grid. Only when the last twelve readings (~4 s) agree within 20 ms, and the delay
        // is plausible (Live's position runs ahead of the audio: −50 … +450 ms), move a quarter of the way to it.
        // A track that drifts against Live's grid (not warped to the project tempo) gives moving readings: not followed.
        if let k = kickOffsetMs, rLen > 0.85, count >= 4 {
            var total = offsetNow + k
            // The kick phase is only known within one beat: pick the plausible delay.
            let beatMs = beatSec * 1000
            while total > 450 { total -= beatMs }
            while total < -50 { total += beatMs }
            delays.append(total)
            if delays.count > 12 { delays.removeFirst() }
            let steady = delays.count == 12 && (delays.max()! - delays.min()!) < 20
            drifting = delays.count == 12 && !steady
            if settings.gridFollowKicks, steady, (-50...450).contains(total) {
                let target = delays.sorted()[6]
                setOffset(offsetNow + (target - offsetNow) * 0.25, quietly: true)
            }
        } else if count < 3 { delays.removeAll(); drifting = false }
        if LiveSync.shared.isLogging {
            LiveSync.shared.log(String(format: "kicks %.1f ms (n=%d, R=%.2f) offset=%.0f bpm=%.2f delays=%@ drifting=%d", kickOffsetMs!, count, rLen,
                                       offsetNow, 60 / beatSec, delays.map { String(format: "%.0f", $0) }.joined(separator: ","), drifting ? 1 : 0))
        }
    }
    static let threeBand: [(UInt32, UInt32, UInt32)] = [(32, 110, 255), (255, 160, 40), (245, 245, 240)]
    private let image = CALayer()
    private var pixels: [UInt32] = []

    override init(_ module: Module, settings: Settings) {
        super.init(module, settings: settings)
        image.contentsGravity = .resize
        image.magnificationFilter = .nearest
        layer?.addSublayer(image)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func drawStatic(_ ctx: CGContext, _ r: NSRect) {
        let t = theme
        let style = settings.scopeStyle
        line(ctx, CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY), t.grid)
        if style != "single" {
            for f in [-0.5, 0.5] {
                let y = r.midY - CGFloat(f) * r.height / 2
                line(ctx, CGPoint(x: r.minX, y: y), CGPoint(x: r.maxX, y: y), t.grid.withAlphaComponent(t.grid.alphaComponent * 0.6))
            }
        }
        if style == "single" {
            for sgn in [-1.0, 1.0] {
                let y = r.midY - CGFloat(sgn * 0.5) * r.height / 2
                line(ctx, CGPoint(x: r.minX, y: y), CGPoint(x: r.maxX, y: y), t.grid, 1, dash: [2, 3])
            }
            drawText("−6", at: NSPoint(x: r.minX + 1, y: r.midY - r.height / 4 - 9), font: mono(7), color: t.dim)
        }
        drawText(settings.scopeSeconds < 1 ? "\(Int(settings.scopeSeconds * 1000)) ms" : "\(num(settings.scopeSeconds, 0)) s",
                 at: NSPoint(x: r.maxX, y: r.minY - 16), font: mono(9), color: t.dim, align: .right)
        var x = r.minX + 64
        if style == "3band" {
            for (k, n) in ["low", "mid", "high"].enumerated() {
                let c = Self.threeBand[k]
                drawText(n, at: NSPoint(x: x, y: r.minY - 16), font: sys(8, .semibold),
                         color: NSColor(srgbRed: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: 1)); x += 26
            }
        } else if style == "rgb" {
            for (n, c) in [("low", NSColor.systemRed), ("mid", NSColor.systemGreen), ("high", NSColor.systemBlue)] {
                drawText(n, at: NSPoint(x: x, y: r.minY - 16), font: sys(8, .semibold), color: c); x += 26
            }
        }
    }

    override func updateLayers(_ s: Snapshot, _ r: NSRect, dt: Double, textTick: Bool) {
        if shouldFreeze(s) {
            if textTick { label("paused", "stopped", at: NSPoint(x: r.minX, y: r.maxY - 10), font: mono(7), color: theme.dim, width: 60) }
            return
        }
        label("paused", "", at: .zero, font: mono(7), color: theme.dim)
        let n = s.scopeMin.count
        let want = max(1, Int(settings.scopeSeconds / s.scopeColumnSeconds))
        let style = settings.scopeStyle
        var peak: Float = 0
        if style != "single", s.scopeLow.count == n {
            shape("wave", path: nil)
            let scale = window?.backingScaleFactor ?? 2
            let W = max(1, Int(r.width * scale)), H = max(2, Int(r.height * scale))
            if pixels.count != W * H { pixels = [UInt32](repeating: 0, count: W * H) }
            if image.frame != r { image.frame = r }
            let half = Float(H) / 2
            let pal = Self.threeBand
            // Smooth like DJ software: each pixel shows the RMS over its own stretch plus a margin either side that
            // covers a cycle of the band's notes: lows ±12 ms, mids ±5 ms, highs ±2 ms (hats stay crisp).
            let wl = max(1, Int(0.012 / s.scopeColumnSeconds)), wm = max(1, Int(0.005 / s.scopeColumnSeconds)), wh = max(1, Int(0.002 / s.scopeColumnSeconds))
            func rms(_ p: [Float], _ a: Int, _ b: Int, _ w: Int) -> Float {
                let a2 = max(0, a - w), b2 = min(n, b + w)
                return ((p[b2] - p[a2]) / Float(b2 - a2)).squareRoot()
            }
            func prefix(_ v: [Float]) -> [Float] {
                var out = [Float](repeating: 0, count: v.count + 1)
                for i in 0..<v.count { out[i + 1] = out[i] + v[i] * v[i] }
                return out
            }
            let pl = prefix(s.scopeLow), pm = prefix(s.scopeMid), ph = prefix(s.scopeHigh)
            pixels.withUnsafeMutableBufferPointer { px in
                for i in 0..<px.count { px[i] = 0 }
                guard n > 1 else { return }
                // Fills rows from the middle out to `ext` pixels, the last one partly (smooth tips).
                func column(_ x: Int, _ v: Float, _ c: (UInt32, UInt32, UInt32)) {
                    let e = min(half, pow(min(1, v), 0.75) * half)
                    guard e > 0.3 else { return }
                    let full = Int(e), frac = e - Float(full)
                    let mid = Int(half)
                    let solid = 0xff00_0000 | (c.0 << 16) | (c.1 << 8) | c.2
                    for d in 0..<full {
                        if mid - 1 - d >= 0 { px[(mid - 1 - d) * W + x] = solid }
                        if mid + d < H { px[(mid + d) * W + x] = solid }
                    }
                    // Partial tip pixel, premultiplied, drawn over what's there.
                    let a = UInt32(frac * 255)
                    guard a > 8 else { return }
                    for y in [mid - 1 - full, mid + full] where y >= 0 && y < H {
                        let old = px[y * W + x], ia = 255 - a
                        func ch(_ sh: UInt32, _ v: UInt32) -> UInt32 { (((old >> sh) & 0xff) * ia + v * a) / 255 }
                        px[y * W + x] = (ch(24, 255) << 24) | (ch(16, c.0) << 16) | (ch(8, c.1) << 8) | ch(0, c.2)
                    }
                }
                for x in 0..<W {
                    // Before the window has filled, the left part stays empty.
                    let a0 = n - want + x * want / W
                    guard a0 >= 0 else { continue }
                    let a = a0, b = min(n, max(a + 1, n - want + (x + 1) * want / W))
                    guard a < n else { continue }
                    for k in a..<b { peak = max(peak, abs(s.scopeMin[k]), abs(s.scopeMax[k])) }
                    let lo = rms(pl, a, b, wl), mi = rms(pm, a, b, wm), hi = rms(ph, a, b, wh)
                    if style == "rgb" {
                        let total = (lo * lo + mi * mi + hi * hi).squareRoot()
                        let m = max(lo, mi, hi, 1e-6)
                        // Colour from the band mix, brightest channel at full; a little white so it never goes muddy.
                        let c = (UInt32(min(255, 40 + 215 * lo / m)), UInt32(min(255, 40 + 215 * mi / m)), UInt32(min(255, 40 + 215 * hi / m)))
                        column(x, total, c)
                    } else {
                        column(x, lo, pal[0]); column(x, mi, pal[1]); column(x, hi, pal[2])
                    }
                }
            }
            let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
            if let provider = CGDataProvider(data: data as CFData),
               let img = CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: W * 4,
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                 provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
                image.contents = img
            }
        } else {
            image.contents = nil
            let bars = CGMutablePath()
            if n > 1 {
                let cols = Int(r.width)
                let mid = r.midY, half = r.height / 2
                for px in 0..<cols {
                    let a0 = n - want + px * want / cols
                    guard a0 >= 0 else { continue }
                    let a = a0, b = min(n, n - want + (px + 1) * want / cols)
                    guard b > a else { continue }
                    var lo = s.scopeMin[a], hi = s.scopeMax[a]
                    for k in a..<b { lo = min(lo, s.scopeMin[k]); hi = max(hi, s.scopeMax[k]) }
                    peak = max(peak, abs(lo), abs(hi))
                    let y0 = mid - CGFloat(min(1, hi)) * half, y1 = mid - CGFloat(max(-1, lo)) * half
                    bars.addRect(CGRect(x: r.minX + CGFloat(px), y: y0, width: 1, height: max(1, y1 - y0)))
                }
            }
            shape("wave", path: bars, fill: theme.lineA.withAlphaComponent(0.85))
        }
        // Grid. With the Kipimo helper in Live and Live playing: Live's bars (with numbers), beats and 16ths.
        // Otherwise a time grid in seconds. Both scroll with the audio; the right edge is "now".
        let len = settings.scopeSeconds
        let minor = CGMutablePath(), mid = CGMutablePath(), major = CGMutablePath()
        var bars: [(CGFloat, Int)] = []
        var cues: [(CGFloat, String)] = []
        var gridNote = ""
        let live = settings.scopeGrid == "live" ? LiveSync.shared.now() : nil
        if settings.scopeGrid != "off", n > 1 {
            func vline(_ p: CGMutablePath, _ x: CGFloat) { p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY)) }
            if var st = live, st.playing {
                let beatSec = 60 / st.bpm
                st.beat -= offsetNow / 1000 / beatSec
                measureKicks(s, beatNow: st.beat, beatSec: beatSec)
                let barBeats = Double(st.num) * 4 / Double(st.den)   // quarter notes per bar
                let visible = len / beatSec
                let unit = visible > 48 ? barBeats : (visible > 6 ? 1 : 0.25)
                var k = Int(((st.beat - visible) / unit).rounded(.up))
                while Double(k) * unit <= st.beat {
                    let b = Double(k) * unit
                    let x = r.maxX - CGFloat((st.beat - b) * beatSec / len) * r.width
                    let barPos = b / barBeats
                    if abs(barPos - barPos.rounded()) < 1e-6 {
                        vline(major, x); bars.append((x, Int(barPos.rounded()) + 1))
                    } else if abs(b - b.rounded()) < 1e-6 { vline(mid, x) } else { vline(minor, x) }
                    k += 1
                }
                // Live's locators in view: a bright line, a flag at the top and the name.
                for c in LiveSync.shared.cues where c.beat <= st.beat && c.beat >= st.beat - visible {
                    let x = r.maxX - CGFloat((st.beat - c.beat) * beatSec / len) * r.width
                    cues.append((x, c.name.isEmpty ? "Locator" : c.name))
                }
                gridNote = "\(num(st.bpm, st.bpm.rounded() == st.bpm ? 0 : 2)) BPM · \(st.num)/\(st.den)"
                if drifting { gridNote += " · kicks drift against Live's grid (track not warped?)" }
                else if let k = kickOffsetMs {
                    let ms = Int(k.rounded())
                    gridNote += " · kicks \(ms > 0 ? "+" : (ms < 0 ? "−" : ""))\(abs(ms)) ms"   // "0 ms", never "−0 ms"
                }
            } else {
                let step = len <= 0.1 ? 0.01 : (len <= 0.5 ? 0.05 : (len <= 1 ? 0.1 : (len <= 2 ? 0.25 : (len <= 4 ? 0.5 : 1))))
                let end = s.scopeEndSeconds
                var k = Int(((end - len) / step).rounded(.up))
                while Double(k) * step <= end {
                    vline(k % 4 == 0 ? major : minor, r.maxX - CGFloat((end - Double(k) * step) / len) * r.width)
                    k += 1
                }
                let stepText = step < 1 ? "\(Int(step * 1000)) ms" : "1 s"
                gridNote = settings.scopeGrid != "live" ? "grid \(stepText)" :
                    (live == nil ? "grid \(stepText) · Live helper not connected" : "grid \(stepText) · Live stopped")
            }
        }
        shape("gridMinor", path: minor, stroke: theme.text.withAlphaComponent(0.08), width: 1)
        shape("gridMid", path: mid, stroke: theme.text.withAlphaComponent(0.18), width: 1)
        shape("gridMajor", path: major, stroke: theme.text.withAlphaComponent(0.42), width: 1)
        // Bar numbers at the top of each bar line (every 2nd or 4th when they'd crowd).
        let every = bars.count > 16 ? 4 : (bars.count > 8 ? 2 : 1)
        var slot = 0
        for (x, number) in bars where (number - 1) % every == 0 && slot < 12 && x > r.minX + 6 {
            let shift: CGFloat = cues.contains { abs($0.0 - x) < 3 } ? 10 : 2   // beside a locator's flag
            label("bar\(slot)", "\(number)", at: NSPoint(x: x + shift, y: r.minY), font: mono(8, .semibold), color: theme.text.withAlphaComponent(0.8), width: 30)
            slot += 1
        }
        while slot < 12 { label("bar\(slot)", "", at: .zero, font: mono(8), color: theme.text); slot += 1 }
        let marks = CGMutablePath(), flags = CGMutablePath()
        let cueColor = theme.warn.blended(withFraction: 0.35, of: .white) ?? theme.warn
        for (k, c) in cues.prefix(6).enumerated() {
            marks.move(to: CGPoint(x: c.0, y: r.minY)); marks.addLine(to: CGPoint(x: c.0, y: r.maxY))
            flags.move(to: CGPoint(x: c.0, y: r.minY)); flags.addLine(to: CGPoint(x: c.0 + 7, y: r.minY + 4.5))
            flags.addLine(to: CGPoint(x: c.0, y: r.minY + 9)); flags.closeSubpath()
            label("cue\(k)", " \(c.1) ", at: NSPoint(x: c.0 + 9, y: r.minY + 11), font: sys(8, .semibold), color: theme.panel,
                  width: min(140, max(30, CGFloat(c.1.count) * 5.6 + 8)), background: cueColor.withAlphaComponent(0.9))
        }
        for k in min(cues.count, 6)..<6 { label("cue\(k)", "", at: .zero, font: sys(8), color: theme.text) }
        shape("cueLines", path: marks, stroke: cueColor, width: 1.5)
        shape("cueFlags", path: flags, fill: cueColor)
        if textTick {
            label("step", gridNote, at: NSPoint(x: r.maxX, y: r.maxY - 10), font: mono(7), color: theme.dim, align: .right, width: 220)
            label("peak", peak > 0 ? "peak \(dbText(dB(Double(peak)))) dBFS" : "", at: NSPoint(x: r.maxX - 44, y: r.minY - 16), font: mono(8),
                  color: peak >= 1 ? theme.over : theme.dim, align: .right, width: 110)
        }
    }

    override func addItems(to menu: NSMenu) {
        menu.addItem(submenu("Style", [("3band", "3-band (rekordbox, CDJ-3000)"), ("rgb", "RGB (classic CDJ)"), ("single", "Single colour")].map { (v, n) in
            Item(n, checked: settings.scopeStyle == v) { [weak self] in self?.settings.scopeStyle = v }
        }))
        var gridItems: [NSMenuItem] = [("live", "Live's bars and beats (needs the Kipimo helper in Live)"), ("seconds", "Seconds"), ("off", "Off")].map { (v, n) in
            Item(n, checked: settings.scopeGrid == v) { [weak self] in self?.settings.scopeGrid = v }
        }
        gridItems.append(.separator())
        let measured = kickOffsetMs.map { " (kicks now \($0 >= 0 ? "+" : "−")\(Int(abs($0).rounded())) ms)" } ?? " (play a track with a steady kick)"
        let align = Item("Line the grid up with the kicks" + measured) { [weak self] in
            guard let self, let k = self.kickOffsetMs else { return }
            self.setOffset((self.offsetNow + k).rounded())
        }
        align.isEnabled = kickOffsetMs != nil
        gridItems.append(align)
        gridItems.append(Item("Follow the kicks automatically", checked: settings.gridFollowKicks) { [weak self] in self?.settings.gridFollowKicks.toggle() })
        gridItems.append(Item("Grid 10 ms later") { [weak self] in guard let self else { return }; self.setOffset(self.offsetNow + 10) })
        gridItems.append(Item("Grid 10 ms earlier") { [weak self] in guard let self else { return }; self.setOffset(self.offsetNow - 10) })
        let lat = LiveSync.shared.latencyMs
        let parts = lat.map { " = Live's plugins \(Int($0.rounded())) + \(Int((offsetNow - $0).rounded()))" } ?? ""
        gridItems.append(Item("Reset grid offset (now \(Int(offsetNow.rounded())) ms\(parts))") { [weak self] in
            self?.setOffset(LiveSync.shared.latencyMs ?? 0)
        })
        menu.addItem(submenu("Grid", gridItems))
        menu.addItem(Item("Keep scrolling when Live stops", checked: settings.scopeRunsWhenStopped) { [weak self] in self?.settings.scopeRunsWhenStopped.toggle() })
        menu.addItem(submenu("Length", Self.lengths.map { v in
            Item(v < 1 ? "\(Int(v * 1000)) ms" : "\(num(v, 0)) s", checked: settings.scopeSeconds == v) { [weak self] in self?.settings.scopeSeconds = v }
        }))
    }
}

// MARK: - Spectrogram

/// Scrolling picture of the spectrum: time runs left to right (newest at the right edge), low notes at the bottom,
/// loudness as colour. One pixel column per new analyser frame (or every 2nd/4th), drawn into a bitmap the GPU shows.
final class SpectrogramModule: ModuleView {
    override var preferredWidth: CGFloat { 0 }
    override var showsTitle: Bool { false }
    override var contentRect: NSRect { bounds.inset(3) }
    private let image = CALayer()
    private var pixels: [UInt32] = []
    private var w = 0, h = 0
    private var lut: [UInt32] = []
    private var lastFrame = -1, step = 0

    override init(_ module: Module, settings: Settings) {
        super.init(module, settings: settings)
        image.magnificationFilter = .linear
        image.contentsGravity = .resize
        layer?.addSublayer(image)
        makeLUT()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func restyle() {
        super.restyle()
        makeLUT()
        pixels = []   // repaint with the new colours
    }

    /// Quiet → loud: panel, dim second colour, second colour, main colour, warning, near white.
    private func makeLUT() {
        let t = Theme.current
        func rgb(_ c: NSColor) -> (Double, Double, Double) {
            let s = c.usingColorSpace(.sRGB) ?? c
            return (Double(s.redComponent), Double(s.greenComponent), Double(s.blueComponent))
        }
        let p = rgb(t.panel), b = rgb(t.lineB), a = rgb(t.lineA), wn = rgb(t.warn)
        let dimB = (p.0 + (b.0 - p.0) * 0.45, p.1 + (b.1 - p.1) * 0.45, p.2 + (b.2 - p.2) * 0.45)
        let stops: [(Double, (Double, Double, Double))] = [(0, p), (0.3, dimB), (0.55, b), (0.75, a), (0.9, wn), (1, (1, 0.97, 0.9))]
        lut = (0..<256).map { i in
            let x = Double(i) / 255
            var k = 0
            while k < stops.count - 2 && x > stops[k + 1].0 { k += 1 }
            let (x0, c0) = stops[k], (x1, c1) = stops[k + 1]
            let f = max(0, min(1, (x - x0) / (x1 - x0)))
            let r = UInt32((c0.0 + (c1.0 - c0.0) * f) * 255), g = UInt32((c0.1 + (c1.1 - c0.1) * f) * 255), bl = UInt32((c0.2 + (c1.2 - c0.2) * f) * 255)
            return 0xff00_0000 | (r << 16) | (g << 8) | bl
        }
    }

    override func updateLayers(_ s: Snapshot, _ r: NSRect, dt: Double, textTick: Bool) {
        let W = max(1, Int(r.width)), H = max(1, Int(r.height))
        if W != w || H != h || pixels.isEmpty {
            w = W; h = H
            pixels = [UInt32](repeating: lut.first ?? 0xff00_0000, count: w * h)
        }
        if image.frame != r { image.frame = r }
        let v = s.spectrumRaw
        guard v.count > 1, s.spectrumFrame != lastFrame else { return }
        lastFrame = s.spectrumFrame
        step += 1
        guard step >= settings.spectrogramStep else { return }
        step = 0
        // Colour range: from the spectrum's floor (at most −90) up to −15 dB, where music's loud parts sit.
        let floor = max(-90, settings.spectrumFloor), top = -15.0, n = v.count
        let w = self.w, h = self.h
        pixels.withUnsafeMutableBufferPointer { px in
            let base = px.baseAddress!
            for row in 0..<h {
                let rowPtr = base + row * w
                rowPtr.update(from: rowPtr + 1, count: w - 1)   // scroll left by one pixel
                let frac = 1 - (Double(row) + 0.5) / Double(h)   // top row = highest frequency
                let pos = frac * Double(n - 1)
                let i = Int(pos), f = Float(pos - Double(i))
                let db = v[i] * (1 - f) + v[min(n - 1, i + 1)] * f
                let norm = max(0, min(1, (Double(db) - floor) / (top - floor)))
                rowPtr[w - 1] = lut[Int(norm * 255)]
            }
        }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return }
        image.contents = img
    }

    override func addItems(to menu: NSMenu) {
        menu.addItem(submenu("Speed", [(1, "Fast"), (2, "Normal"), (4, "Slow")].map { (v, n) in
            Item(n, checked: settings.spectrogramStep == v) { [weak self] in self?.settings.spectrogramStep = v }
        }))
    }
}

// MARK: - Correlation

/// Phase correlation on its own: the reading now, a −1…+1 bar with the lowest dip of the last 3 s held, and a short
/// history so a moment that went out of phase can still be seen after it passed.
/// +1 = mono, 0 = left and right unrelated (wide), below 0 = out of phase (parts cancel when played in mono).
/// The measurement itself is the Stereo meter's (~300 ms average), for the whole mix or one of its four bands.
final class CorrelationModule: ModuleView {
    override var preferredWidth: CGFloat { 220 }
    static let bandTitles = ["Lows < 150 Hz", "Mids 150 Hz–1.5 kHz", "Highs 1.5–7 kHz", "Air > 7 kHz"]
    private var history: [(t: Double, v: Double)] = []   // v is NaN while silent
    private var clock = 0.0
    private var measuring: Int?

    private func layout(_ r: NSRect) -> (track: NSRect, graph: NSRect?) {
        let track = NSRect(x: r.minX + 1, y: r.minY + 24, width: r.width - 2, height: 6)
        let top = track.maxY + 16
        let graph = settings.correlationHistory > 0 && r.maxY - top >= 18 ? NSRect(x: r.minX, y: top, width: r.width, height: r.maxY - top) : nil
        return (track, graph)
    }
    private func color(_ v: Double) -> NSColor { v < 0 ? theme.over : (v < 0.3 ? theme.warn : theme.ok) }

    override func drawStatic(_ ctx: CGContext, _ r: NSRect) {
        let t = theme
        let (tr, graph) = layout(r)
        let b = settings.correlationBand
        drawText(b >= 0 && b < 4 ? Self.bandTitles[b] : "whole mix", at: NSPoint(x: r.maxX, y: r.minY - 16), font: sys(8), color: t.dim, align: .right)
        t.grid.setFill(); NSBezierPath(roundedRect: tr, xRadius: 3, yRadius: 3).fill()
        t.over.withAlphaComponent(0.18).setFill()
        NSBezierPath(roundedRect: NSRect(x: tr.minX, y: tr.minY, width: tr.width / 2, height: tr.height), xRadius: 3, yRadius: 3).fill()
        for (fx, text) in [(0.0, "−1"), (0.5, "0"), (0.75, "+.5"), (1.0, "+1")] {
            let x = tr.minX + tr.width * CGFloat(fx)
            line(ctx, CGPoint(x: x, y: tr.maxY + 1), CGPoint(x: x, y: tr.maxY + 3), t.dim)
            drawText(text, at: NSPoint(x: min(max(x, tr.minX + 5), tr.maxX - 5), y: tr.maxY + 3), font: mono(7), color: t.dim, align: .center)
        }
        guard let g = graph else { return }
        line(ctx, CGPoint(x: g.minX, y: g.midY), CGPoint(x: g.maxX, y: g.midY), t.grid)
        line(ctx, CGPoint(x: g.minX, y: g.minY + g.height / 4), CGPoint(x: g.maxX, y: g.minY + g.height / 4), t.grid, 1, dash: [2, 3])
        drawText("\(Int(settings.correlationHistory)) s", at: NSPoint(x: g.minX + 1, y: g.maxY - 9), font: mono(6), color: t.dim)
    }

    override func updateLayers(_ s: Snapshot, _ r: NSRect, dt: Double, textTick: Bool) {
        let t = theme
        let (tr, graph) = layout(r)
        let b = settings.correlationBand
        if measuring != b { measuring = b; history = [] }   // a different band: start the history again
        clock += dt
        // Silence (or a band with nothing in it) has no correlation worth showing.
        let maxE = max(1e-12, s.bandEnergy.max() ?? 0)
        let silent = max(s.rms.0, s.rms.1) < -60 || (b >= 0 && b < 4 && s.bandEnergy[b] < maxE * 1e-4)
        let value = b >= 0 && b < 4 ? s.bandCorrelation[b] : s.correlation
        let v = silent ? Double.nan : min(1, max(-1, value))
        history.append((clock, v))
        let keep = max(3, settings.correlationHistory)
        if let i = history.firstIndex(where: { $0.t >= clock - keep }), i > 0 { history.removeFirst(i) }
        let recent = history.filter { $0.t >= clock - 3 && !$0.v.isNaN }.map(\.v)
        let lowest = recent.min()

        func x(_ v: Double) -> CGFloat { tr.midX + CGFloat(v) * tr.width / 2 }
        if v.isNaN {
            shape("bar", path: nil); shape("hold", path: nil)
        } else {
            let p = CGMutablePath()
            p.addRect(NSRect(x: min(tr.midX, x(v)), y: tr.minY, width: abs(x(v) - tr.midX), height: tr.height))
            p.addEllipse(in: NSRect(x: x(v) - 5, y: tr.midY - 5, width: 10, height: 10))
            shape("bar", path: p, fill: color(v))
            if let lo = lowest, lo < v - 0.02 {
                let hp = CGMutablePath(); hp.addRect(NSRect(x: x(lo) - 1, y: tr.minY - 3, width: 2, height: tr.height + 6))
                shape("hold", path: hp, fill: lo < 0 ? t.over : t.dim)
            } else { shape("hold", path: nil) }
        }

        if let g = graph, history.count > 1 {
            let span = settings.correlationHistory
            func gx(_ time: Double) -> CGFloat { g.maxX - CGFloat((clock - time) / span) * g.width }
            func gy(_ v: Double) -> CGFloat { g.midY - CGFloat(v) * (g.height / 2 - 1) }
            let lineP = CGMutablePath(), neg = CGMutablePath()
            // One point per pixel column at most: the lowest value in it, so short dips aren't lost.
            var col = Int.min, colV = Double.nan, colT = 0.0, drawing = false
            var points: [(CGFloat, Double)] = []
            for h in history where h.t >= clock - span {
                let c = Int(gx(h.t))
                if c != col {
                    if col != Int.min { points.append((gx(colT), colV)) }
                    col = c; colV = h.v; colT = h.t
                } else if !h.v.isNaN { colV = colV.isNaN ? h.v : min(colV, h.v) }
            }
            if col != Int.min { points.append((gx(colT), colV)) }
            var run: [(CGFloat, Double)] = []
            func flush() {
                guard run.count > 1 else { run = []; return }
                // Out-of-phase part filled down from the zero line.
                neg.move(to: CGPoint(x: run[0].0, y: g.midY))
                for (px, pv) in run { neg.addLine(to: CGPoint(x: px, y: gy(min(0, pv)))) }
                neg.addLine(to: CGPoint(x: run.last!.0, y: g.midY)); neg.closeSubpath()
                run = []
            }
            for (px, pv) in points {
                if pv.isNaN { drawing = false; flush(); continue }
                let pt = CGPoint(x: px, y: gy(pv))
                if drawing { lineP.addLine(to: pt) } else { lineP.move(to: pt); drawing = true }
                run.append((px, pv))
            }
            flush()
            shape("neg", path: neg, fill: t.over.withAlphaComponent(0.55))
            shape("line", path: lineP, stroke: t.lineA, width: 1.3)
        } else { shape("neg", path: nil); shape("line", path: nil) }

        if textTick {
            let text = v.isNaN ? "–" : String(format: "%+.2f", v).replacingOccurrences(of: "-", with: "−")
            label("value", text, at: NSPoint(x: r.minX, y: r.minY - 1), font: mono(15, .semibold), color: v.isNaN ? t.dim : (v < 0 ? t.over : t.text), width: 80)
            let note = v.isNaN ? "" : (v < 0 ? "out of phase" : (v < 0.3 ? "wide" : (v > 0.95 ? "mono" : "")))
            let lowText = lowest.map { "lowest " + String(format: "%+.2f", $0).replacingOccurrences(of: "-", with: "−") } ?? ""
            label("note", [note, lowText].filter { !$0.isEmpty }.joined(separator: " · "), at: NSPoint(x: r.maxX, y: r.minY + 4),
                  font: sys(8), color: (lowest ?? 1) < 0 ? t.over : t.dim, align: .right, width: 140)
        }
    }

    override func addItems(to menu: NSMenu) {
        let bands = [(-1, "Whole mix")] + Self.bandTitles.enumerated().map { ($0.offset, $0.element) }
        menu.addItem(submenu("Measure", bands.map { (v, n) in
            Item(n, checked: settings.correlationBand == v) { [weak self] in self?.settings.correlationBand = v }
        }))
        menu.addItem(submenu("History", [(5.0, "5 s"), (10, "10 s"), (30, "30 s"), (0, "Off")].map { (v, n) in
            Item(n, checked: settings.correlationHistory == v) { [weak self] in self?.settings.correlationHistory = v }
        }))
    }
}
