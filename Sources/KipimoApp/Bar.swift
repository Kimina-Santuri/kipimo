import AppKit
import KipimoCore

/// Borderless panel that never steals focus from Live.
class BarPanel: NSPanel {
    init(frame: NSRect = NSRect(x: 200, y: 600, width: 1200, height: 124)) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        minSize = NSSize(width: 120, height: 60)
        // 8-bit backing: on wide-colour screens macOS picks 16-bit float, which made drawing ~5× dearer.
        depthLimit = .twentyfourBitRGB
        colorSpace = .sRGB
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// An invisible strip you drag to resize: the bar's bottom edge (height) or a meter window's corner (both ways).
final class ResizeGrip: NSView {
    enum Mode { case height, width, corner }
    /// For a width grip: the meter whose right edge it is.
    weak var module: ModuleView?
    let mode: Mode
    /// Called with how far the mouse has moved since the drag began (screen points; y positive = down).
    var onDrag: ((CGFloat, CGFloat) -> Void)?
    var onBegin: (() -> Void)?
    var onEnd: (() -> Void)?
    private var start: NSPoint?
    private var tracking: NSTrackingArea?

    init(_ mode: Mode) { self.mode = mode; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        // .activeAlways: the panels never become key, and cursor rects only work in key windows.
        let ta = NSTrackingArea(rect: bounds, options: [.cursorUpdate, .mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(ta); tracking = ta
    }
    private var cursor: NSCursor { mode == .height ? .resizeUpDown : (mode == .width ? .resizeLeftRight : .crosshair) }
    override func cursorUpdate(with event: NSEvent) { cursor.set() }
    override func mouseEntered(with event: NSEvent) { cursor.set() }
    override func mouseExited(with event: NSEvent) { if start == nil { NSCursor.arrow.set() } }

    override func draw(_ dirtyRect: NSRect) {
        guard mode == .corner, let ctx = NSGraphicsContext.current?.cgContext else { return }
        // Three short diagonal lines, like a window's resize corner.
        let c = Theme.current.dim
        for k in 0..<3 {
            let o = CGFloat(k) * 3.5 + 3
            line(ctx, CGPoint(x: bounds.maxX - o, y: bounds.maxY - 2), CGPoint(x: bounds.maxX - 2, y: bounds.maxY - o), c, 1)
        }
    }

    override func mouseDown(with event: NSEvent) { start = NSEvent.mouseLocation; onBegin?() }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = NSEvent.mouseLocation
        onDrag?(p.x - start.x, start.y - p.y)
    }
    override func mouseUp(with event: NSEvent) { start = nil; onEnd?(); NSCursor.arrow.set() }
}

/// Lays the modules out left to right in the saved order; the flexible ones (spectrum, spectrogram) share what's left.
/// Drag a meter sideways to move it; drag the bottom edge to change the bar's height.
final class BarView: NSView {
    let settings: Settings
    var modules: [ModuleView] = []
    var message: String?            // shown over the bar when nothing is being measured
    let grip = ResizeGrip(.height)
    private var dragOrder: [Module]?  // order while a meter is being dragged (saved on release)
    private var widthGrips: [ResizeGrip] = []
    private var dragWidth: (module: Module, width: CGFloat)?   // while an edge is being dragged
    private var widthAtStart: CGFloat = 0
    private var dragged: ModuleView?
    private var grabOffset: CGFloat = 0
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { settings.placement == .floating }

    init(settings: Settings, modules: [ModuleView]) {
        self.settings = settings
        self.modules = modules
        super.init(frame: .zero)
        for m in modules where !settings.isDetached(m.module) { addSubview(m); m.bar = self }
        addSubview(grip)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Puts a meter back (after its own window closed).
    func adopt(_ m: ModuleView) {
        m.bar = self
        addSubview(m, positioned: .below, relativeTo: overlay)
        needsLayout = true
    }

    private var inBar: [ModuleView] {
        let order = dragOrder ?? settings.moduleOrder
        return order.compactMap { o in modules.first { $0.module == o && $0.superview === self } }
    }

    override func layout() {
        super.layout()
        modules.forEach { $0.isHidden = !settings.isShown($0.module) }
        let shown = inBar.filter { settings.isShown($0.module) }
        let pad: CGFloat = 3
        // A meter's width: being dragged > dragged earlier > its natural width (0 = flexible, shares the rest).
        func want(_ m: ModuleView) -> CGFloat {
            if let d = dragWidth, d.module == m.module { return d.width }
            return settings.moduleWidth(m.module) ?? m.preferredWidth
        }
        var fixed: CGFloat = 0, flexCount = 0
        for m in shown { let w = want(m); if w > 0 { fixed += w } else { flexCount += 1 } }
        let avail = bounds.width - pad * 2
        // Squeeze the fixed modules evenly if the bar is narrow.
        let squeeze = fixed > 0 ? min(1, max(0.4, (avail - CGFloat(flexCount) * 140) / fixed)) : 1
        let flexW = flexCount > 0 ? max(120, (avail - fixed * squeeze) / CGFloat(flexCount)) : 0
        var x = pad
        for m in shown {
            let ww = want(m)
            let w = ww > 0 ? (flexCount == 0 ? avail * ww / fixed : ww * squeeze) : flexW
            let f = NSRect(x: x, y: pad, width: w, height: bounds.height - pad * 2)
            if m !== dragged { m.frame = f } else { m.setFrameSize(f.size) }
            x += w
        }
        layoutWidthGrips(shown)
        grip.frame = NSRect(x: 0, y: bounds.height - 5, width: bounds.width, height: 5)
        overlay.frame = bounds
    }

    // MARK: dragging a meter's right edge (width)

    private func layoutWidthGrips(_ shown: [ModuleView]) {
        let edges = Array(shown.dropLast())   // the last meter's right edge is the bar's edge
        while widthGrips.count < edges.count {
            let g = ResizeGrip(.width)
            g.onBegin = { [weak self, weak g] in
                guard let self, let m = g?.module else { return }
                self.widthAtStart = m.frame.width
            }
            g.onDrag = { [weak self, weak g] dx, _ in
                guard let self, let m = g?.module else { return }
                let w = min(self.bounds.width * 0.7, max(100, (self.widthAtStart + dx).rounded()))
                self.dragWidth = (m.module, w)
                self.needsLayout = true
            }
            g.onEnd = { [weak self] in
                guard let self, let d = self.dragWidth else { return }
                self.dragWidth = nil
                self.settings.setModuleWidth(d.module, d.width)
            }
            addSubview(g)
            widthGrips.append(g)
        }
        for (k, g) in widthGrips.enumerated() {
            if k < edges.count {
                g.module = edges[k]
                g.isHidden = false
                g.frame = NSRect(x: edges[k].frame.maxX - 3, y: 0, width: 6, height: bounds.height - 5)
            } else { g.isHidden = true; g.module = nil }
        }
    }

    // MARK: dragging a meter

    func beginDrag(_ m: ModuleView, at p: NSPoint) {
        dragOrder = settings.moduleOrder
        dragged = m
        grabOffset = convert(p, from: nil).x - m.frame.minX
        // On top of the others while dragged. (Re-adding the view would end the drag: macOS stops sending it the mouse.)
        m.layer?.zPosition = 10
        m.alphaValue = 0.85
    }

    func moveDrag(_ m: ModuleView, to p: NSPoint) {
        guard var order = dragOrder else { return }
        let x = convert(p, from: nil).x - grabOffset
        m.setFrameOrigin(NSPoint(x: max(0, min(bounds.width - m.frame.width, x)), y: m.frame.minY))
        // Its place: after every other shown meter whose middle is left of the dragged meter's middle.
        let mid = m.frame.midX
        let others = inBar.filter { $0 !== m && settings.isShown($0.module) }
        let before = others.filter { $0.frame.midX < mid }.count
        order.removeAll { $0 == m.module }
        let shownOrder = order.filter { o in others.contains { $0.module == o } }
        let anchor = before < shownOrder.count ? order.firstIndex(of: shownOrder[before])! : order.count
        order.insert(m.module, at: anchor)
        if order != dragOrder { dragOrder = order; needsLayout = true }
    }

    func endDrag(_ m: ModuleView) {
        m.alphaValue = 1
        m.layer?.zPosition = 0
        dragged = nil
        if let order = dragOrder { dragOrder = nil; settings.moduleOrder = order }
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        t.bg.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: settings.placement == .dock ? 0 : 9, yRadius: settings.placement == .dock ? 0 : 9).fill()
    }

    func drawMessage() {
        // Drawn by an overlay so the modules underneath keep their last picture.
        overlay.message = message
        overlay.isHidden = message == nil
        overlay.frame = bounds
        overlay.needsDisplay = true
    }

    lazy var overlay: MessageOverlay = {
        let o = MessageOverlay()
        addSubview(o, positioned: .below, relativeTo: grip)
        return o
    }()
}

final class MessageOverlay: NSView {
    var message: String?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let message else { return }
        let t = Theme.current
        t.panel.withAlphaComponent(0.85).setFill(); bounds.fill()
        let font = sys(13, .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: t.text]
        let size = (message as NSString).size(withAttributes: attrs)
        (message as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attrs)
    }
}

/// A meter in its own window: drag it anywhere, resize it from the bottom-right corner.
final class ModuleWindow: BarPanel {
    let moduleView: ModuleView

    init(_ m: ModuleView, frame: NSRect) {
        moduleView = m
        super.init(frame: frame)
        minSize = NSSize(width: 140, height: 70)
        m.bar = nil
        contentView = ModuleHost(m)
    }
}

final class ModuleHost: NSView {
    let module: ModuleView
    let grip = ResizeGrip(.corner)
    private var startFrame = NSRect.zero
    override var isFlipped: Bool { true }

    init(_ m: ModuleView) {
        module = m
        super.init(frame: .zero)
        addSubview(m)
        addSubview(grip)
        grip.onBegin = { [weak self] in self?.startFrame = self?.window?.frame ?? .zero }
        grip.onDrag = { [weak self] dx, dy in
            guard let self, let w = self.window else { return }
            let s = self.startFrame
            let width = max(w.minSize.width, s.width + dx), height = max(w.minSize.height, s.height + dy)
            w.setFrame(NSRect(x: s.minX, y: s.maxY - height, width: width, height: height), display: true)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        module.frame = bounds.insetBy(dx: 3, dy: 3)
        grip.frame = NSRect(x: bounds.maxX - 16, y: bounds.maxY - 16, width: 14, height: 14)
    }
    override func draw(_ dirtyRect: NSRect) {
        Theme.current.bg.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
    }
}
