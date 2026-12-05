// swiftc Sources/KipimoApp/DockFrameCache.swift scripts/test/dock-cache.swift -o /tmp/kipimo-dock-test
import Foundation
import CoreGraphics

@main struct DockCacheTest {
    static func main() {
        var cache = DockFrameCache()
        let frame = CGRect(x: 100, y: 600, width: 1200, height: 124)
        precondition(cache.fallback(now: 0, dragging: true) == nil)
        cache.record(frame, windowID: 42, now: 10)
        precondition(cache.fallback(now: 10.5, dragging: false)?.frame == frame)
        precondition(cache.fallback(now: 11, dragging: false)?.windowID == 42)
        // A long drag is allowed to outlast the ordinary AX-read grace period.
        precondition(cache.fallback(now: 30, dragging: true)?.frame == frame)
        precondition(cache.fallback(now: 31, dragging: false)?.frame == frame)
        precondition(cache.fallback(now: 33, dragging: false) == nil)
        let moved = frame.offsetBy(dx: 40, dy: -10)
        cache.record(moved, windowID: 43, now: 34)
        precondition(cache.fallback(now: 35, dragging: false)?.frame == moved)
        // Explicit hide, quit, loss of permission or minimise must not retain a stale bar.
        cache.clear()
        precondition(cache.fallback(now: 35, dragging: true) == nil)
        print("Dock continuity: transient failure, long drag, release grace, timeout, recovery and clear passed.")
    }
}
