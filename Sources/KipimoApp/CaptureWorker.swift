import Foundation

/// A bounded, cancellable worker. Cancellation waits for an in-progress action, so a new source
/// can safely reuse the single-producer/single-consumer ring. No worker holds Capture forever.
final class CaptureWorker {
    private final class Gate {
        let lock = NSLock()
        var running = true
        func active() -> Bool { lock.withLock { running } }
        func stop() { lock.withLock { running = false } }
    }
    private let queue: DispatchQueue
    private let timer: DispatchSourceTimer
    private let gate = Gate()
    private let key = DispatchSpecificKey<Bool>()

    init(label: String, interval: TimeInterval, action: @escaping () -> Void) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
        queue.setSpecific(key: key, value: true)
        timer = DispatchSource.makeTimerSource(queue: queue)
        let gate = self.gate
        timer.setEventHandler { if gate.active() { action() } }
        timer.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(1))
        timer.resume()
    }
    /// Change the pace (safe from inside the action): Capture slows down while the input is silent.
    func setInterval(_ interval: TimeInterval, leeway: DispatchTimeInterval) {
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: leeway)
    }
    func stop() {
        gate.stop(); timer.cancel()
        // The last weak Capture reference can disappear at the end of its own action.
        if DispatchQueue.getSpecific(key: key) != true { queue.sync {} }
    }
    deinit { stop() }
}
