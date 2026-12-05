// Run: swiftc Sources/KipimoApp/CaptureWorker.swift scripts/test/worker.swift -o /tmp/kipimo-worker-test && /tmp/kipimo-worker-test
import Foundation

@main struct WorkerTest {
    static func main() {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let stopped = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var calls = 0
        let worker = CaptureWorker(label: "kipimo.test", interval: 0.001) {
            lock.withLock { calls += 1 }
            entered.signal()
            release.wait()
        }
        precondition(entered.wait(timeout: .now() + 2) == .success)
        DispatchQueue.global().async { worker.stop(); stopped.signal() }
        precondition(stopped.wait(timeout: .now() + 0.02) == .timedOut,
                     "stop must wait for an in-progress action")
        release.signal()
        precondition(stopped.wait(timeout: .now() + 2) == .success)
        precondition(entered.wait(timeout: .now() + 0.02) == .timedOut,
                     "no actions may run after stop")
        precondition(lock.withLock { calls } == 1)
        worker.stop() // repeated cancellation is safe

        // The owning Capture can be released by the worker itself at the end of drainAudio.
        let destroyed = DispatchSemaphore(value: 0)
        final class Owner {
            var worker: CaptureWorker?
            let destroyed: DispatchSemaphore
            init(_ destroyed: DispatchSemaphore) { self.destroyed = destroyed }
            func tick() { worker?.stop(); worker = nil; destroyed.signal() }
        }
        let owner = Owner(destroyed)
        let ready = DispatchSemaphore(value: 0)
        owner.worker = CaptureWorker(label: "kipimo.self-stop", interval: 1) { [weak owner] in
            ready.wait(); owner?.tick()
        }
        ready.signal()
        precondition(destroyed.wait(timeout: .now() + 2) == .success,
                     "stopping on the worker queue must not deadlock")
        print("Worker cancellation, quiescence, repeated stop and self-stop passed.")
    }
}
