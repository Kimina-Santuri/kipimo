import AppKit
import ApplicationServices

/// Keeps the bar on top of Live's main window: right above it when there's room, otherwise Live's window
/// is pushed down by the bar's height (and given the room back when docking ends). Needs Accessibility.
final class LiveDock {
    /// Where the bar goes (AppKit coordinates, nil = hide), whether Live or Kipimo is in front, and Live's main
    /// window id (so the bar can sit just above it when another app is in front).
    var onFrame: ((NSRect?, Bool, Int?) -> Void)?
    var barHeight: CGFloat = 124
    private(set) var active = false
    private var app: NSRunningApplication?
    private var axApp: AXUIElement?
    private var observer: AXObserver?
    private var window: AXUIElement?
    private var timer: Timer?
    private var settle: Timer?
    private var pushed: (window: AXUIElement, by: CGFloat)?
    private var lastLiveFrame: CGRect?
    private var frameCache = DockFrameCache()

    static var trusted: Bool { AXIsProcessTrusted() }
    static func askForTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func start() {
        active = true
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(appsChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appsChanged), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appsChanged), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        // AX notifications cover moves and resizes; the timer catches anything they miss.
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.update() }
        appsChanged()
    }

    func stop() {
        active = false
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        timer?.invalidate(); timer = nil
        settle?.invalidate(); settle = nil
        detach()
        giveRoomBack()
    }

    @objc private func appsChanged() {
        let live = NSRunningApplication.runningApplications(withBundleIdentifier: "com.ableton.live").first
        if live?.processIdentifier != app?.processIdentifier {
            detach()
            app = live
            if let live { attach(live) }
        }
        update()
    }

    private func attach(_ live: NSRunningApplication) {
        let el = AXUIElementCreateApplication(live.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 0.3)
        axApp = el
        var obs: AXObserver?
        let cb: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            Unmanaged<LiveDock>.fromOpaque(refcon).takeUnretainedValue().update()
        }
        guard AXObserverCreate(live.processIdentifier, cb, &obs) == .success, let obs else { return }
        observer = obs
        let me = Unmanaged.passUnretained(self).toOpaque()
        for n in [kAXMainWindowChangedNotification, kAXFocusedWindowChangedNotification, kAXWindowMovedNotification,
                  kAXWindowResizedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                  kAXApplicationHiddenNotification, kAXApplicationShownNotification] {
            AXObserverAddNotification(obs, el, n as CFString, me)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
    }

    private func detach() {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
        observer = nil; axApp = nil; window = nil; app = nil
        frameCache.clear(); lastLiveFrame = nil
        settle?.invalidate(); settle = nil
    }

    private static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v as? T
    }

    private static func frame(of w: AXUIElement) -> CGRect? {
        guard let posV: AXValue = attr(w, kAXPositionAttribute), let sizeV: AXValue = attr(w, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(posV, .cgPoint, &p); AXValueGetValue(sizeV, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    private static func setFrame(_ w: AXUIElement, _ r: CGRect) {
        var p = r.origin, s = r.size
        if let pv = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv) }
        if let sv = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv) }
    }

    /// AX uses top-left origin on the primary screen; AppKit bottom-left.
    private static func toAppKit(_ r: CGRect) -> NSRect {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    /// Top of the usable area (below the menu bar) of the screen holding `r`, in AX coordinates.
    private static func visibleTop(for r: CGRect) -> CGFloat {
        let h = NSScreen.screens.first?.frame.height ?? 0
        let ak = toAppKit(r)
        let screen = NSScreen.screens.first { $0.frame.intersects(ak) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return 0 }
        return h - vf.maxY
    }

    func update() {
        guard active else { return }
        guard let app, let axApp, !app.isTerminated, !app.isHidden, LiveDock.trusted else {
            frameCache.clear()
            onFrame?(nil, false, nil)
            return
        }
        // The bar stays visible when another app is in front (just above Live's window, so that app covers both).
        let front = NSWorkspace.shared.frontmostApplication
        let liveFront = front?.processIdentifier == app.processIdentifier || front?.processIdentifier == getpid()
        // Follow Live's main window only: the largest standard window. Settings, export and other dialogs are ignored.
        // A failed AX read is not evidence that Live's window disappeared. Its UI thread
        // may be busy with a drag/drop or a plug-in opening. Keep the previous placement.
        if let window, let minimized: Bool = LiveDock.attr(window, kAXMinimizedAttribute), minimized {
            frameCache.clear()
        }
        guard let w = LiveDock.mainWindow(axApp), let f = LiveDock.frame(of: w) else {
            settle?.invalidate(); settle = nil
            let held = frameCache.fallback(now: ProcessInfo.processInfo.systemUptime,
                                           dragging: NSEvent.pressedMouseButtons & 1 != 0)
            onFrame?(held?.frame, liveFront, held?.windowID)
            return
        }
        window = w
        let wid = LiveDock.windowID(pid: app.processIdentifier, frame: f)
        let onFrame: (NSRect) -> Void = { [weak self] r in
            guard let self else { return }
            self.frameCache.record(r, windowID: wid, now: ProcessInfo.processInfo.systemUptime)
            self.onFrame?(r, liveFront, wid)
        }
        let fullScreen: Bool = LiveDock.attr(w, "AXFullScreen") ?? false
        if fullScreen {
            // Live's own Space: lay the bar over the bottom edge of the screen (Live can't be moved there).
            onFrame(LiveDock.toAppKit(CGRect(x: f.minX, y: f.maxY - barHeight, width: f.width, height: barHeight)))
            return
        }
        let top = LiveDock.visibleTop(for: f)
        if f.minY - barHeight >= top - 1 {
            onFrame(LiveDock.toAppKit(CGRect(x: f.minX, y: f.minY - barHeight, width: f.width, height: barHeight)))
        } else {
            // No room above: put the bar at the top and, once the window stops moving, push Live down.
            onFrame(LiveDock.toAppKit(CGRect(x: f.minX, y: top, width: f.width, height: barHeight)))
            if lastLiveFrame != f {
                settle?.invalidate()
                settle = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in self?.makeRoom() }
            }
        }
        lastLiveFrame = f
    }

    /// Live's largest standard, not minimised window.
    private static func mainWindow(_ axApp: AXUIElement) -> AXUIElement? {
        guard let windows: [AXUIElement] = attr(axApp, kAXWindowsAttribute) else { return nil }
        var best: (AXUIElement, CGFloat)?
        for w in windows {
            let sub: String? = attr(w, kAXSubroleAttribute)
            guard sub == nil || sub == (kAXStandardWindowSubrole as String) else { continue }
            if let minimized: Bool = attr(w, kAXMinimizedAttribute), minimized { continue }
            guard let f = frame(of: w), f.width > 300, f.height > 200 else { continue }
            let area = f.width * f.height
            if best == nil || area > best!.1 { best = (w, area) }
        }
        return best?.0
    }

    /// The window server's id for Live's window with this frame (top-left coordinates, like AX).
    private static func windowID(pid: pid_t, frame f: CGRect) -> Int? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid && (w[kCGWindowLayer as String] as? Int ?? -1) == 0 {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if abs(r.minX - f.minX) < 2 && abs(r.minY - f.minY) < 2 && abs(r.width - f.width) < 2 && abs(r.height - f.height) < 2 {
                return w[kCGWindowNumber as String] as? Int
            }
        }
        return nil
    }

    private func makeRoom() {
        guard active, let w = window, let f = LiveDock.frame(of: w) else { return }
        let top = LiveDock.visibleTop(for: f)
        let need = top + barHeight - f.minY
        guard need > 0.5 else { return }
        LiveDock.setFrame(w, CGRect(x: f.minX, y: f.minY + need, width: f.width, height: max(300, f.height - need)))
        if let p = pushed, CFEqual(p.window, w) { pushed = (w, p.by + need) } else { pushed = (w, need) }
        update()
    }

    /// Gives Live back the height it lent the bar.
    func giveRoomBack() {
        guard let p = pushed, let f = LiveDock.frame(of: p.window) else { pushed = nil; return }
        let top = LiveDock.visibleTop(for: f)
        let by = min(p.by, f.minY - top)
        if by > 0.5 { LiveDock.setFrame(p.window, CGRect(x: f.minX, y: f.minY - by, width: f.width, height: f.height + by)) }
        pushed = nil
    }
}
