// Renders the Correlation meter off-screen with made-up readings into PNGs (no window shown, no audio, own defaults).
// Build: see scripts/test/correlation-render.sh
import AppKit
import KipimoCore

@main struct CorrelationRender {
    static func main() {
        let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp"
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Theme.followLive = false
        let settings = Settings()
        for (name, appearance, band, hist, height) in [("dark", NSAppearance.Name.darkAqua, -1, 10.0, 168.0),
                                                        ("light", .aqua, -1, 10, 124),
                                                        ("low-band", .darkAqua, 0, 30, 124),
                                                        ("short", .darkAqua, -1, 10, 80)] {
            app.appearance = NSAppearance(named: appearance)
            settings.correlationBand = band
            settings.correlationHistory = hist
            settings.fps = 30
            let m = CorrelationModule(.correlation, settings: settings)
            let size = NSSize(width: 220, height: height - 6)
            let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            win.appearance = app.appearance
            win.contentView = m
            m.frame = NSRect(origin: .zero, size: size)
            m.restyle()
            // 10 s at 30 fps: mostly in phase, a silent gap at 3 s, a dip out of phase at 6–7 s, wide at the end.
            for i in 0..<300 {
                let time = Double(i) / 30
                var s = Snapshot()
                s.rms = (-18, -19)
                s.bandEnergy = [1, 0.5, 0.2, 0.05]
                var c = 0.82 + 0.08 * sin(time * 3)
                if time > 6 && time < 7 { c = -0.45 + 0.1 * sin(time * 20) }
                if time > 8.5 { c = 0.2 }
                if time > 3 && time < 3.5 { s.rms = (-90, -90) }
                s.correlation = c
                s.bandCorrelation = [c - 0.1, c, c, c]
                m.update(s, dt: 1.0 / 30)
            }
            m.display()
            let scale: CGFloat = 2
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                       bytesPerRow: 0, bitsPerPixel: 0)!
            let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
            ctx.scaleBy(x: scale, y: scale)
            // Backing so the panel's rounded corners show against the bar colour.
            ctx.setFillColor(Theme.current.bg.cgColor); ctx.fill(CGRect(origin: .zero, size: size))
            ctx.translateBy(x: 0, y: size.height); ctx.scaleBy(x: 1, y: -1)   // the view is flipped
            m.layer!.render(in: ctx)
            let path = "\(out)/correlation-\(name).png"
            try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
            print(path)
        }
    }
}
