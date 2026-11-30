import AppKit

/// Reads the colour theme Ableton Live is using, so the bar looks like part of Live.
///
/// Live keeps the chosen theme's file name in its binary Preferences.cfg (as a UTF-16 string, e.g.
/// "Default Dark Cool Medium") and the colours in `<name>.ask` (XML) inside the app or the User Library.
/// Live writes Preferences.cfg when it quits, so a theme change shows here after Live restarts.
final class LiveTheme {
    static let shared = LiveTheme()
    private(set) var theme: Theme?
    private(set) var name: String?
    private var stamp = ""

    /// Re-reads when Live, its version or its preferences file changed. Returns true if the colours changed.
    @discardableResult
    func refresh() -> Bool {
        // Live not found: keep the last theme.
        guard let (app, prefs) = locate() else { return false }
        let mtime = (try? FileManager.default.attributesOfItem(atPath: prefs.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let key = "\(app.path)|\(prefs.path)|\(mtime)|\(dark)"
        if key == stamp { return false }
        stamp = key
        let themeDirs = [app.appendingPathComponent("Contents/App-Resources/Themes"),
                         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Ableton/User Library/Themes")]
        guard let found = Self.themeName(prefs: prefs, dirs: themeDirs, systemDark: dark),
              let colors = Self.parse(found.file) else { return false }
        name = found.name
        theme = Self.makeTheme(colors)
        return true
    }

    /// The running Live (or the newest installed one) and its Preferences.cfg.
    private func locate() -> (URL, URL)? {
        let fm = FileManager.default
        let prefsRoot = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/Ableton")
        var app: URL? = NSWorkspace.shared.runningApplications
            .first { ($0.bundleIdentifier ?? "").hasPrefix("com.ableton.live") }?.bundleURL
        if app == nil {
            app = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Applications"), includingPropertiesForKeys: nil))?
                .filter { $0.lastPathComponent.hasPrefix("Ableton Live") && $0.pathExtension == "app" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }.last
        }
        guard let app else { return nil }
        // "12.4.25b2 (2026-…)" → prefs folder "Live 12.4.25b2"
        if let v = Bundle(url: app)?.infoDictionary?["CFBundleShortVersionString"] as? String,
           let ver = v.split(separator: " ").first {
            let p = prefsRoot.appendingPathComponent("Live \(ver)/Preferences.cfg")
            if fm.fileExists(atPath: p.path) { return (app, p) }
        }
        // Otherwise the most recently written preferences.
        let newest = (try? fm.contentsOfDirectory(at: prefsRoot, includingPropertiesForKeys: [.contentModificationDateKey]))?
            .map { $0.appendingPathComponent("Preferences.cfg") }
            .filter { fm.fileExists(atPath: $0.path) }
            .max { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
        return newest.map { (app, $0) }
    }

    /// Finds which theme file name is stored in the preferences (a length-prefixed UTF-16 string).
    static func themeName(prefs: URL, dirs: [URL], systemDark: Bool) -> (name: String, file: URL)? {
        guard let data = try? Data(contentsOf: prefs) else { return nil }
        var files: [String: URL] = [:]
        for d in dirs {
            for f in (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "ask" {
                files[f.deletingPathExtension().lastPathComponent] = f
            }
        }
        var best: (name: String, end: Int)?
        for name in files.keys {
            var needle = Data()
            var len = UInt32(name.utf16.count).littleEndian
            withUnsafeBytes(of: &len) { needle.append(contentsOf: $0) }
            needle.append(name.data(using: .utf16LittleEndian)!)
            if let r = data.range(of: needle), best == nil || name.count > best!.name.count {
                best = (name, r.upperBound)
            }
        }
        guard let found = best else { return nil }
        var name = found.name
        let end = found.end
        // After the name come UseDefault and FollowSystemMode (one byte each, as far as can be seen).
        // With "follow macOS" on, the stored name is the last one Live resolved, so swap Dark/Light here.
        if end + 1 < data.count, data[data.startIndex + end + 1] == 1, name.hasPrefix("Default ") {
            let swapped = systemDark ? name.replacingOccurrences(of: " Light ", with: " Dark ")
                                     : name.replacingOccurrences(of: " Dark ", with: " Light ")
            if files[swapped] != nil { name = swapped }
        }
        return files[name].map { (name, $0) }
    }

    /// `<Key Value="#rrggbb[aa]" />` pairs, plus the StandardVuMeter colours as "Vu.<Key>".
    static func parse(_ url: URL) -> [String: NSColor]? {
        guard let xml = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var out: [String: NSColor] = [:]
        var prefix = ""
        for raw in xml.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == "<StandardVuMeter>" { prefix = "Vu."; continue }
            if line.hasPrefix("</") { prefix = ""; continue }
            guard line.hasPrefix("<"), let sp = line.firstIndex(of: " "),
                  let v = line.range(of: "Value=\"#") else { continue }
            let key = String(line[line.index(after: line.startIndex)..<sp])
            let hex = line[v.upperBound...].prefix { $0 != "\"" }
            if let c = color(String(hex)) { out[prefix + key] = c }
        }
        return out.isEmpty ? nil : out
    }

    static func color(_ hex: String) -> NSColor? {
        guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else { return nil }
        let rgba = hex.count == 6 ? (v << 8) | 0xff : v
        return NSColor(srgbRed: CGFloat((rgba >> 24) & 0xff) / 255, green: CGFloat((rgba >> 16) & 0xff) / 255,
                       blue: CGFloat((rgba >> 8) & 0xff) / 255, alpha: CGFloat(rgba & 0xff) / 255)
    }

    /// Live's device displays (EQ Eight, Spectrum) are the model: the meters use the display colours,
    /// the bar around them uses Live's surface colour, warnings use the mixer meter's colours.
    static func makeTheme(_ c: [String: NSColor]) -> Theme {
        func k(_ key: String, _ fallback: String) -> NSColor { c[key] ?? color(fallback)! }
        let display = k("RetroDisplayBackground", "16181f")
        let title = k("RetroDisplayTitle", "b3b4bd")
        return Theme(
            bg: k("SurfaceBackground", "333540"),
            panel: display,
            grid: k("RetroDisplayBackgroundLine", "3b3d48"),
            text: title,
            dim: k("RetroDisplayScaleText", "848591"),
            lineA: k("RetroDisplayForeground", "ffad56"),
            lineB: k("RetroDisplayForeground2", "03c3d5"),
            ok: k("Vu.Minimum", "00f758"),
            warn: k("Vu.BelowZeroDecibel1", "ffd100"),
            over: k("Vu.Maximum", "ff0a0a"),
            barText: k("ControlForeground", "b3b4bd"))
    }
}
