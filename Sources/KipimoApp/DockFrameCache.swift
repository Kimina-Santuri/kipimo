import Foundation
import CoreGraphics

/// Live can temporarily stop answering Accessibility queries while dragging or loading a plug-in.
/// Keep the last placement through that gap; explicit hiding/minimising bypasses this cache.
struct DockFrameCache {
    private var placement: (frame: CGRect, windowID: Int?)?
    private var lastAvailable = -Double.infinity
    private let grace = 2.0

    mutating func record(_ frame: CGRect, windowID: Int?, now: TimeInterval) {
        placement = (frame, windowID)
        lastAvailable = now
    }

    mutating func fallback(now: TimeInterval, dragging: Bool) -> (frame: CGRect, windowID: Int?)? {
        if dragging, placement != nil { lastAvailable = now }
        return now - lastAvailable <= grace ? placement : nil
    }

    mutating func clear() {
        placement = nil
        lastAvailable = -.infinity
    }
}
