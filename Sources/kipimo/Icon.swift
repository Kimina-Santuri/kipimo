import AppKit

/// Draws the app icon: a needle over a spectrum curve on charcoal.
func drawIcon(to path: String) {
    let size = 1024.0
    let img = NSImage(size: NSSize(width: size, height: size))
    img.lockFocus()
    let r = NSRect(x: 100, y: 100, width: 824, height: 824)
    NSColor(srgbRed: 0.075, green: 0.075, blue: 0.082, alpha: 1).setFill()
    NSBezierPath(roundedRect: r, xRadius: 185, yRadius: 185).fill()
    // Spectrum curve, warm.
    let curve = NSBezierPath()
    for i in 0...60 {
        let x = 170 + Double(i) / 60 * 684
        let t = Double(i) / 60
        let y = 230 + 210 * exp(-pow((t - 0.22) * 4.2, 2)) + 120 * exp(-pow((t - 0.62) * 6, 2)) + 40 * sin(t * 30) * (1 - t)
        i == 0 ? curve.move(to: NSPoint(x: x, y: y)) : curve.line(to: NSPoint(x: x, y: y))
    }
    let fill = curve.copy() as! NSBezierPath
    fill.line(to: NSPoint(x: 854, y: 200)); fill.line(to: NSPoint(x: 170, y: 200)); fill.close()
    NSColor(srgbRed: 0.96, green: 0.66, blue: 0.24, alpha: 0.22).setFill(); fill.fill()
    NSColor(srgbRed: 0.96, green: 0.66, blue: 0.24, alpha: 1).setStroke()
    curve.lineWidth = 22; curve.lineJoinStyle = .round; curve.stroke()
    // Arc and needle, teal.
    let pivot = NSPoint(x: 512, y: 300)
    let arc = NSBezierPath()
    arc.appendArc(withCenter: pivot, radius: 470, startAngle: 145, endAngle: 35, clockwise: true)
    NSColor(white: 1, alpha: 0.35).setStroke(); arc.lineWidth = 16; arc.stroke()
    let needle = NSBezierPath()
    needle.move(to: pivot)
    needle.line(to: NSPoint(x: pivot.x + 440 * cos(62 * .pi / 180), y: pivot.y + 440 * sin(62 * .pi / 180)))
    NSColor(srgbRed: 0.27, green: 0.78, blue: 0.74, alpha: 1).setStroke(); needle.lineWidth = 26; needle.lineCapStyle = .round; needle.stroke()
    NSColor(srgbRed: 0.93, green: 0.91, blue: 0.87, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: pivot.x - 34, y: pivot.y - 34, width: 68, height: 68)).fill()
    img.unlockFocus()
    guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { return }
    try? png.write(to: URL(fileURLWithPath: path))
}
