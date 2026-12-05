import Foundation

/// Exact energy counts and sums in an AVL tree. Gating and percentile queries take O(log n),
/// without sorting the whole session every time the UI asks for a snapshot.
struct EnergyDistribution {
    private final class Node {
        let energy: Double
        var copies = 1, count = 1, height = 1
        var sum: Double
        var left: Node?, right: Node?
        init(_ energy: Double) { self.energy = energy; sum = energy }
        func update() {
            height = 1 + max(left?.height ?? 0, right?.height ?? 0)
            count = copies + (left?.count ?? 0) + (right?.count ?? 0)
            sum = energy * Double(copies) + (left?.sum ?? 0) + (right?.sum ?? 0)
        }
    }
    private var root: Node?
    var count: Int { root?.count ?? 0 }
    mutating func insert(_ energy: Double) {
        guard energy.isFinite, energy > 0 else { return }
        root = Self.insert(root, energy)
    }
    private static func rotateLeft(_ n: Node) -> Node {
        let r = n.right!; n.right = r.left; r.left = n; n.update(); r.update(); return r
    }
    private static func rotateRight(_ n: Node) -> Node {
        let l = n.left!; n.left = l.right; l.right = n; n.update(); l.update(); return l
    }
    private static func insert(_ node: Node?, _ e: Double) -> Node {
        guard let n = node else { return Node(e) }
        if e == n.energy { n.copies += 1 }
        else if e < n.energy { n.left = insert(n.left, e) }
        else { n.right = insert(n.right, e) }
        n.update()
        let balance = (n.left?.height ?? 0) - (n.right?.height ?? 0)
        if balance > 1 {
            if e > n.left!.energy { n.left = rotateLeft(n.left!) }
            return rotateRight(n)
        }
        if balance < -1 {
            if e < n.right!.energy { n.right = rotateRight(n.right!) }
            return rotateLeft(n)
        }
        return n
    }
    func above(_ threshold: Double) -> (sum: Double, count: Int) {
        func visit(_ n: Node?) -> (Double, Int) {
            guard let n else { return (0, 0) }
            if n.energy <= threshold { return visit(n.right) }
            let l = visit(n.left)
            return (l.0 + n.energy * Double(n.copies) + (n.right?.sum ?? 0),
                    l.1 + n.copies + (n.right?.count ?? 0))
        }
        return visit(root)
    }
    func percentile(_ p: Double, above threshold: Double) -> Double? {
        let kept = above(threshold).count
        guard kept > 0 else { return nil }
        var rank = count - kept + Int((Double(kept - 1) * min(1, max(0, p))).rounded())
        var node = root
        while let n = node {
            let left = n.left?.count ?? 0
            if rank < left { node = n.left }
            else if rank < left + n.copies { return n.energy }
            else { rank -= left + n.copies; node = n.right }
        }
        return nil
    }
    mutating func reset() { root = nil }
}
