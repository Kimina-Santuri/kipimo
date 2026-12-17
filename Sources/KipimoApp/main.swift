import AppKit
import KipimoCore
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let settings = Settings()
    let capture = Capture()
    let dock = LiveDock()
    var panel: BarPanel!
    var bar: BarView!
    var loudness: LoudnessModule!
    var modules: [ModuleView] = []
    var statusItem: NSStatusItem!
    var tick: Timer?
    var lastTick = Date()
    var silenceArmed = false
    var probeEnd: Date?
    var themeTimer: Timer?
    var windows: [Module: ModuleWindow] = [:]
    var heightAtDragStart: CGFloat = 124
    var draggedHeight: CGFloat?

    // MARK: bar height by dragging

    func dragHeight(_ dy: CGFloat) {
        let h = min(320, max(80, (heightAtDragStart + dy).rounded()))
        draggedHeight = h
        if settings.placement == .dock {
            dock.barHeight = h
            dock.update()
        } else {
            var f = panel.frame
            f.origin.y = f.maxY - h; f.size.height = h
            panel.setFrame(f, display: true)
        }
    }

    func endHeightDrag() {
        guard let h = draggedHeight else { return }
        draggedHeight = nil
        settings.barHeight = h
        if settings.placement == .dock { dock.giveRoomBack(); dock.update() }
        else { settings.floatingFrame = panel.frame }
    }

    // MARK: meters in their own windows

    func toggleWindow(_ m: ModuleView) {
        if let w = windows[m.module] {
            settings.setDetachedFrame(m.module, w.frame)
            w.orderOut(nil)
            windows[m.module] = nil
            settings.setDetached(m.module, false)
            bar.adopt(m)
        } else {
            let start = m.window?.convertToScreen(m.convert(m.bounds, to: nil))
            settings.setDetached(m.module, true)
            m.removeFromSuperview()
            bar.needsLayout = true
            if settings.detachedFrame(m.module) == nil, let start {
                settings.setDetachedFrame(m.module, NSRect(x: start.minX, y: start.minY - start.height - 20, width: max(220, start.width), height: max(140, start.height)))
            }
            openWindow(m)
        }
    }

    func openWindow(_ m: ModuleView) {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1400, height: 900)
        let f = settings.detachedFrame(m.module) ?? NSRect(x: screen.midX - 160, y: screen.midY - 100, width: 320, height: 200)
        let w = ModuleWindow(m, frame: f)
        windows[m.module] = w
        for n in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in
                self?.settings.setDetachedFrame(m.module, w.frame)
            }
        }
        if settings.showBar { w.orderFrontRegardless() }
    }

    /// Meter windows stack like the bar: over Live while Live (or Kipimo) is in front, otherwise just above Live.
    func detachedFollow(front: Bool, liveWindow: Int?) {
        for w in windows.values where settings.showBar {
            if front { w.level = .floating; w.orderFrontRegardless() }
            else { w.level = .normal; if let id = liveWindow { w.order(.above, relativeTo: id) } }
        }
    }

    func checkTheme() {
        guard settings.colors == "live", LiveTheme.shared.refresh() else { return }
        restyleAll()
    }

    func restyleAll() {
        modules.forEach { $0.restyle() }
        bar.needsDisplay = true
        bar.drawMessage()
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        loudness = LoudnessModule(.loudness, settings: settings)
        loudness.onReset = { [weak self] in self?.capture.analyzer?.resetLoudness() }
        modules = [loudness, VUModule(.vu, settings: settings), SpectrumModule(.spectrum, settings: settings),
                   SpectrogramModule(.spectrogram, settings: settings),
                   StereoModule(.stereo, settings: settings),
                   CorrelationModule(.correlation, settings: settings), ScopeModule(.scope, settings: settings)]
        panel = BarPanel()
        bar = BarView(settings: settings, modules: modules)
        panel.contentView = bar
        ModuleView.toggleWindow = { [weak self] m in self?.toggleWindow(m) }
        for m in modules where settings.isDetached(m.module) { openWindow(m) }
        // Drag the bar's bottom edge to change its height.
        bar.grip.onBegin = { [weak self] in self?.heightAtDragStart = self?.settings.barHeight ?? 124 }
        bar.grip.onDrag = { [weak self] _, dy in self?.dragHeight(dy) }
        bar.grip.onEnd = { [weak self] in self?.endHeightDrag() }

        capture.configure = { [weak self] a in self?.apply(to: a) }
        capture.onStatus = { [weak self] _ in DispatchQueue.main.async { self?.refreshMessage() } }
        dock.onFrame = { [weak self] f, front, wid in self?.dockFrame(f, front: front, liveWindow: wid) }
        settings.onChange = { [weak self] in self?.settingsChanged() }

        Theme.followLive = settings.colors == "live"
        LiveTheme.shared.refresh()
        LiveSync.shared.start()
        // Live's theme: Live writes Preferences.cfg when it quits, so check when Live starts or quits and when the
        // Mac switches light/dark; a slow timer (60 s) is only a safety net. (Every 2 s cost ~1 % CPU: each check
        // asks Launch Services for every running app's bundle id.)
        themeTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.checkTheme() }
        themeTimer?.tolerance = 10
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if (app?.bundleIdentifier ?? "").hasPrefix("com.ableton.live") {
                    // Preferences.cfg is written as Live quits: look again a moment later too.
                    self?.checkTheme()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.checkTheme() }
                }
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.checkTheme() }
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "gauge.with.needle", accessibilityDescription: "Kipimo")
        let menu = NSMenu(); menu.delegate = self
        statusItem.menu = menu

        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--file"), i + 1 < args.count {
            capture.muteTapped = true   // keeps settingsChanged from switching the source
            capture.startFile(URL(fileURLWithPath: args[i + 1]))
        } else if let i = args.firstIndex(of: "--probe-pid"), i + 1 < args.count, let pid = Int32(args[i + 1]) {
            capture.muteTapped = true
            capture.start(.pid(pid))
        } else {
            capture.start(settings.source)
        }
        applyPlacement()
        restartTimer()

        // `--probe SECONDS`: log what's measured to ~/Library/Logs/Kipimo-probe.log, then quit (for testing).
        if let i = args.firstIndex(of: "--probe"), i + 1 < args.count, let secs = Double(args[i + 1]) {
            probeEnd = Date().addingTimeInterval(secs)
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        dock.stop()
        capture.stop()
    }

    // MARK: settings

    func apply(to a: Analyzer) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            a.spectrumView = self.settings.spectrumView
            a.spectrumTilt = self.settings.spectrumTilt
            a.scopeSeconds = self.settings.scopeSeconds
            a.spectrumSpeed = self.settings.spectrumSpeed
            a.spectrumFull = self.settings.spectrumFull
        }
    }

    func settingsChanged() {
        if let a = capture.analyzer { apply(to: a) }
        if capture.source != settings.source, !capture.muteTapped { capture.start(settings.source) }
        dock.barHeight = settings.barHeight
        applyPlacement()
        bar.needsLayout = true
        Theme.followLive = settings.colors == "live"
        restyleAll()
        restartTimer()
    }

    func applyPlacement() {
        dock.barHeight = settings.barHeight
        guard settings.showBar else { dock.stop(); panel.orderOut(nil); windows.values.forEach { $0.orderOut(nil) }; return }
        windows.values.forEach { if !$0.isVisible { $0.orderFrontRegardless() } }
        if settings.placement == .dock {
            if !LiveDock.trusted { LiveDock.askForTrust() }
            if !dock.active { dock.start() } else { dock.update() }
        } else {
            if dock.active { dock.stop() }
            var f = settings.floatingFrame ?? NSRect(x: 120, y: (NSScreen.main?.visibleFrame.maxY ?? 900) - 160, width: 1200, height: settings.barHeight)
            f.size.height = settings.barHeight
            panel.setFrame(f, display: true)
            panel.orderFrontRegardless()
        }
        refreshMessage()
    }

    private var lastStacking: (front: Bool, window: Int?)?
    /// Live or Kipimo in front: the bar floats over Live. Another app in front: the bar drops to normal level,
    /// just above Live's window, so the other app's windows cover it like they cover Live.
    func dockFrame(_ f: NSRect?, front: Bool, liveWindow: Int?) {
        guard settings.placement == .dock, settings.showBar else { return }
        guard let f else {
            if panel.isVisible { panel.orderOut(nil) }
            lastStacking = nil
            return
        }
        if panel.frame != f { panel.setFrame(f, display: true) }
        let stacking = (front, liveWindow)
        if !panel.isVisible || lastStacking?.front != stacking.0 || lastStacking?.window != stacking.1 {
            if front {
                panel.level = .floating
                panel.orderFrontRegardless()
            } else {
                panel.level = .normal
                if let w = liveWindow { panel.order(.above, relativeTo: w) } else { panel.orderFrontRegardless() }
            }
            lastStacking = stacking
        }
        detachedFollow(front: front, liveWindow: liveWindow)
    }

    func refreshMessage() {
        var msg: String?
        switch capture.status {
        case .waiting(let s): msg = s
        case .failed(let s): msg = s
        case .idle: msg = "Not listening"
        case .listening:
            if Date().timeIntervalSince(capture.lastAudio) > 3 {
                msg = "No sound yet from \(capture.source.title). If Live is playing, allow Kipimo under System Settings > Privacy & Security > Screen & System Audio Recording."
            }
        }
        if settings.placement == .dock && !LiveDock.trusted {
            msg = "To sit on Live's window, allow Kipimo under System Settings > Privacy & Security > Accessibility (or choose Floating bar in the menu)."
        }
        if bar.message != msg { bar.message = msg; bar.drawMessage() }
    }

    func installHelper() {
        let alert = NSAlert()
        if let err = LiveSync.installHelper() {
            alert.messageText = "Couldn't install the Live helper"
            alert.informativeText = err
        } else {
            alert.messageText = "Live helper installed"
            alert.informativeText = """
            So Kipimo can show Live's bars and beats:
            1. Restart Live (it looks for helpers when it starts).
            2. In Live, open Settings > Link, Tempo & MIDI.
            3. In an empty Control Surface slot choose "Kipimo" (leave Input and Output on None).
            The helper only tells Kipimo the song position, tempo and time signature, on this Mac.
            """
        }
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: drawing

    func restartTimer() {
        tick?.invalidate()
        let t = Timer(timeInterval: 1 / settings.fps, repeats: true) { [weak self] _ in self?.frame() }
        RunLoop.main.add(t, forMode: .common)
        tick = t
    }

    func frame() {
        let now = Date()
        let dt = now.timeIntervalSince(lastTick); lastTick = now
        if Int(now.timeIntervalSinceReferenceDate * 2) != Int((now.timeIntervalSinceReferenceDate - dt) * 2) { refreshMessage() }
        guard let a = capture.analyzer else { return }
        // Auto reset: after 3 s of silence, the next sound starts a new measurement.
        if settings.autoReset {
            let quiet = now.timeIntervalSince(capture.lastLoud) > 3
            if quiet { silenceArmed = true } else if silenceArmed { silenceArmed = false; a.resetLoudness() }
        }
        if let end = probeEnd { probe(a, end) }
        guard panel.isVisible else { return }
        // Idle bars cost almost nothing: with no sound for a while, draw 4 times a second.
        if now.timeIntervalSince(capture.lastAudio) > 2, Int(now.timeIntervalSinceReferenceDate * 30) % 8 != 0 { return }
        let s = a.snapshot()
        for m in modules where !m.isHidden { m.update(s, dt: dt) }
    }

    var probeLines: [String] = []
    func probe(_ a: Analyzer, _ end: Date) {
        if Int(Date().timeIntervalSinceReferenceDate * 30) % 15 == 0 {
            let s = a.snapshot()
            probeLines.append(String(format: "%@ status=%@ M=%.1f S=%.1f I=%.1f TP=%.1f corr=%.2f vuL=%.1f", ISO8601DateFormatter().string(from: Date()),
                                     "\(capture.status)", s.momentary, s.shortTerm, s.integrated, s.truePeakMax, s.correlation, s.vu.0))
        }
        if Date() > end {
            let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Kipimo-probe.log")
            probeLines.insert("theme=\(LiveTheme.shared.name ?? "none") colors=\(settings.colors)", at: 0)
            try? probeLines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }

    // MARK: menu bar

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status: String
        switch capture.status {
        case .listening(let s, let rate): status = "Listening to \(s) · \(String(format: "%g", rate / 1000)) kHz"
        case .waiting(let s): status = s
        case .failed(let s): status = s
        case .idle: status = "Not listening"
        }
        let head = NSMenuItem(title: status, action: nil, keyEquivalent: ""); head.isEnabled = false
        menu.addItem(head)
        menu.addItem(.separator())
        menu.addItem(Item("Show bar", checked: settings.showBar, key: "b") { [weak self] in self?.settings.showBar.toggle() })
        menu.addItem(submenu("Position", [
            Item("On Live's window", checked: settings.placement == .dock) { [weak self] in self?.settings.placement = .dock },
            Item("Floating bar (drag it anywhere)", checked: settings.placement == .floating) { [weak self] in
                guard let self else { return }
                if self.settings.placement == .dock { self.settings.floatingFrame = self.panel.frame }
                self.settings.placement = .floating
            },
        ]))
        var sources: [NSMenuItem] = [
            Item("Ableton Live", checked: settings.source == .live) { [weak self] in self?.settings.source = .live },
            Item("All Mac sound", checked: settings.source == .allSound) { [weak self] in self?.settings.source = .allSound },
        ]
        var seen = Set<String>()
        let others = CA.processes().filter { p in
            !p.bundleID.isEmpty && !p.bundleID.hasPrefix("com.ableton.live") && p.pid != getpid() && CA.isRunningOutput(p.object) && seen.insert(p.bundleID).inserted
        }
        if !others.isEmpty || { if case .app = settings.source { return true }; return false }() {
            sources.append(.separator())
            if case .app(let id, let name) = settings.source, !others.contains(where: { $0.bundleID == id }) {
                sources.append(Item(name, checked: true) {})
            }
            for p in others {
                let name = p.name
                sources.append(Item(name, checked: settings.source == .app(p.bundleID, name)) { [weak self] in self?.settings.source = .app(p.bundleID, name) })
            }
        }
        menu.addItem(submenu("Listen to", sources))
        menu.addItem(submenu("Meters", Module.allCases.map { m in
            Item(m.title, checked: settings.isShown(m)) { [weak self] in
                guard let self else { return }; self.settings.setShown(m, !self.settings.isShown(m))
            }
        }))
        let liveName = LiveTheme.shared.name.map { " (\($0))" } ?? " (not found yet)"
        menu.addItem(submenu("Colours", [
            Item("Follow Live's theme" + liveName, checked: settings.colors == "live") { [weak self] in
                self?.settings.colors = "live"; self?.checkTheme()
            },
            Item("Kipimo (follows macOS light/dark)", checked: settings.colors == "own") { [weak self] in self?.settings.colors = "own" },
        ]))
        menu.addItem(submenu("Bar height", [("Small", 96.0), ("Medium", 124), ("Large", 168)].map { (name, h) in
            Item(name, checked: settings.barHeight == h) { [weak self] in self?.settings.barHeight = h }
        }))
        menu.addItem(submenu("Loudness target", LoudnessModule.targets.map { t in
            Item(t.0, checked: settings.target == t.1) { [weak self] in self?.settings.target = t.1 }
        }))
        menu.addItem(Item("Reset loudness", key: "r") { [weak self] in self?.capture.analyzer?.resetLoudness() })
        menu.addItem(Item("Reset after 3 s of silence", checked: settings.autoReset) { [weak self] in self?.settings.autoReset.toggle() })
        menu.addItem(.separator())
        menu.addItem(submenu("Frame rate", [15.0, 30, 60].map { v in
            Item("\(Int(v)) fps", checked: settings.fps == v) { [weak self] in self?.settings.fps = v }
        }))
        let login = SMAppService.mainApp
        menu.addItem(Item("Open at login", checked: login.status == .enabled) {
            if login.status == .enabled { try? login.unregister() } else { try? login.register() }
        })
        let helperInstalled = FileManager.default.fileExists(atPath: LiveSync.installedURL.appendingPathComponent("__init__.py").path)
        let helperStatus = LiveSync.shared.connected ? "Live helper: connected" : (helperInstalled ? "Live helper: installed, not connected" : "Live helper: not installed")
        let helperHead = NSMenuItem(title: helperStatus, action: nil, keyEquivalent: ""); helperHead.isEnabled = false
        menu.addItem(submenu("Live helper (bars and beats)", [
            helperHead,
            Item(helperInstalled ? "Reinstall the helper into Live" : "Install the helper into Live…") { [weak self] in self?.installHelper() },
        ]))
        menu.addItem(submenu("Permissions", [
            Item("Audio recording…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
            },
            Item("Accessibility (to sit on Live's window)…") {
                LiveDock.askForTrust()
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            },
        ]))
        menu.addItem(.separator())
        menu.addItem(Item("Quit Kipimo", key: "q") { NSApp.terminate(nil) })
    }
}

// Remember the floating bar's place when the user moves or resizes it.
final class FrameSaver: NSObject {
    let settings: Settings
    init(_ s: Settings, panel: NSPanel) {
        settings = s
        super.init()
        for n in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            NotificationCenter.default.addObserver(forName: n, object: panel, queue: .main) { [weak self] note in
                guard let self, self.settings.placement == .floating, let w = note.object as? NSWindow else { return }
                self.settings.floatingFrame = w.frame
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
var saver: FrameSaver?
DispatchQueue.main.async { if let p = delegate.panel { saver = FrameSaver(delegate.settings, panel: p) } }
app.run()
