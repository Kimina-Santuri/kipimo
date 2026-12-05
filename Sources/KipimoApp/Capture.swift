import AppKit
import AVFoundation
import CoreAudio
import Foundation
import KipimoCore
import KipimoRing

/// What Kipimo listens to.
enum Source: Equatable, Codable {
    case live                 // Ableton Live (any version: bundle id com.ableton.live*)
    case app(String, String)  // bundle id, display name
    case allSound             // everything the Mac plays, except Kipimo
    case pid(Int32)           // one process by id (testing: `--probe-pid`)

    var title: String {
        switch self {
        case .live: return "Ableton Live"
        case .app(_, let name): return name
        case .allSound: return "All Mac sound"
        case .pid(let p): return "process \(p)"
        }
    }
}

/// A process Core Audio knows about (anything that has opened audio).
struct AudioProcess {
    let object: AudioObjectID
    let pid: pid_t
    let bundleID: String
    var name: String {
        NSRunningApplication(processIdentifier: pid)?.localizedName ?? bundleID
    }
}

enum CA {
    static func get<T>(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let err = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, $0) }
        return err == noErr ? value : nil
    }

    static func string(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    static func processes() -> [AudioProcess] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard let pid = get(id, kAudioProcessPropertyPID, pid_t(0)) else { return nil }
            return AudioProcess(object: id, pid: pid, bundleID: string(id, kAudioProcessPropertyBundleID) ?? "")
        }
    }

    static func isRunningOutput(_ obj: AudioObjectID) -> Bool {
        (get(obj, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0) != 0
    }
}

/// Taps the chosen source, keeps the tap alive as apps start and quit, and feeds an Analyzer.
final class Capture {
    enum Status: Equatable {
        case idle
        case waiting(String)     // e.g. "Waiting for Ableton Live"
        case listening(String, Double)
        case failed(String)
    }

    private(set) var status: Status = .idle { didSet { if status != oldValue { onStatus?(status) } } }
    var onStatus: ((Status) -> Void)?
    /// Called on the analysis thread whenever a new Analyzer is made (sample rate change).
    var configure: ((Analyzer) -> Void)?

    private let lock = NSLock()
    private var _analyzer: Analyzer?
    var analyzer: Analyzer? { lock.withLock { _analyzer } }

    private(set) var source: Source = .live
    /// Testing only: the tapped process is silenced on the speakers while Kipimo hears it.
    var muteTapped = false
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var tappedObjects: [AudioObjectID] = []
    private var tapFormat = AudioStreamBasicDescription()
    private var watchTimer: Timer?
    private let ring = kp_ring_create(1 << 17)!   // ~2.7 s at 48 kHz
    private var analysisWorker: CaptureWorker?
    private var fileWorker: CaptureWorker?
    private let ioQueue = DispatchQueue(label: "kipimo.io", qos: .userInteractive)
    /// Last time audio arrived (any level), for the "is anything coming in" hint.
    private var _lastAudio = Date.distantPast, _lastLoud = Date.distantPast
    var lastAudio: Date { lock.withLock { _lastAudio } }
    var lastLoud: Date { lock.withLock { _lastLoud } }

    deinit { stop(); kp_ring_destroy(ring) }

    func start(_ source: Source) {
        stop()
        self.source = source
        refresh()
        watchTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func stop() {
        watchTimer?.invalidate(); watchTimer = nil
        teardown()
        status = .idle
    }

    /// Which process objects the current source means right now.
    private func targets() -> [AudioObjectID]? {
        if case .allSound = source { return nil }    // no need to list every audio process (each a property read)
        let procs = CA.processes()
        switch source {
        case .live:
            return procs.filter { $0.bundleID.hasPrefix("com.ableton.live") }.map(\.object)
        case .app(let id, _):
            return procs.filter { $0.bundleID == id }.map(\.object)
        case .allSound:
            return nil
        case .pid(let p):
            return procs.filter { $0.pid == p }.map(\.object)
        }
    }

    private func refresh() {
        let want = targets()
        if let want, want.isEmpty {
            if tapID != kAudioObjectUnknown { teardown() }
            status = .waiting("Waiting for \(source.title)")
            return
        }
        let wantList = want ?? []
        // Rebuild when the processes changed or the tap's format changed (e.g. Live switched to 96 kHz).
        if tapID != kAudioObjectUnknown {
            let fmt = CA.get(tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription())
            if wantList.sorted() == tappedObjects.sorted(), let fmt, fmt.mSampleRate == tapFormat.mSampleRate,
               fmt.mChannelsPerFrame == tapFormat.mChannelsPerFrame {
                return
            }
            teardown()
        }
        build(processes: wantList, global: want == nil)
    }

    private func build(processes: [AudioObjectID], global: Bool) {
        let desc: CATapDescription
        if global {
            let me = CA.processes().filter { $0.pid == getpid() }.map(\.object)
            desc = CATapDescription(stereoGlobalTapButExcludeProcesses: me)
        } else {
            desc = CATapDescription(stereoMixdownOfProcesses: processes)
        }
        desc.uuid = UUID()
        desc.name = "Kipimo"
        desc.isPrivate = true
        desc.muteBehavior = muteTapped ? .muted : .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr else { status = .failed("Couldn't tap \(source.title) (error \(err))"); return }
        tapID = tap
        tappedObjects = processes

        guard let fmt = CA.get(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription()) else {
            teardown(); status = .failed("Couldn't read the tap's format"); return
        }
        tapFormat = fmt

        // A private aggregate device made only of the tap: no output device, so no extra inputs to sort out.
        let agg: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Kipimo",
            kAudioAggregateDeviceUIDKey: "ke.co.kimina.kipimo.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        var aggID = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(agg as CFDictionary, &aggID)
        guard err == noErr else { teardown(); status = .failed("Couldn't make the listening device (error \(err))"); return }
        aggregateID = aggID

        let nonInterleaved = fmt.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let channels = max(1, fmt.mChannelsPerFrame)
        let ring = self.ring
        var proc: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&proc, aggID, ioQueue) { _, inData, _, _, _ in
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            guard abl.count > 0 else { return }
            if nonInterleaved || abl.count > 1 {
                guard let l = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return }
                let frames = Int(abl[0].mDataByteSize) / MemoryLayout<Float>.size
                let r = abl.count > 1 ? abl[1].mData?.assumingMemoryBound(to: Float.self) : nil
                kp_ring_write_planar(ring, l, r, frames)
            } else {
                guard let d = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return }
                let frames = Int(abl[0].mDataByteSize) / MemoryLayout<Float>.size / Int(channels)
                kp_ring_write_interleaved(ring, d, frames, channels)
            }
        }
        guard err == noErr, let proc else { teardown(); status = .failed("Couldn't start listening (error \(err))"); return }
        procID = proc
        let rate = fmt.mSampleRate
        let a = Analyzer(sampleRate: rate)
        configure?(a)
        a.ignoreTruePeak()
        lock.withLock { _analyzer = a }
        err = AudioDeviceStart(aggID, proc)
        guard err == noErr else { teardown(); status = .failed("Couldn't start listening (error \(err))"); return }
        startAnalysis()
        status = .listening(source.title, rate)
    }

    private func teardown() {
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        ioQueue.sync {}  // any callback already dispatched must finish before reusing/freeing the ring
        fileWorker?.stop(); fileWorker = nil
        analysisWorker?.stop(); analysisWorker = nil
        kp_ring_clear(ring)
        lock.withLock { _analyzer = nil; _lastAudio = .distantPast; _lastLoud = .distantPast }
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
        tappedObjects = []
    }

    /// Testing without sound: feeds a file into the meters at real-time pace, looping. Nothing is played.
    func startFile(_ url: URL) {
        stop()
        guard let file = try? AVAudioFile(forReading: url),
              let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buf)) != nil, let ch = buf.floatChannelData else {
            status = .failed("Couldn't read \(url.lastPathComponent)"); return
        }
        let rate = file.processingFormat.sampleRate
        let frames = Int(buf.frameLength)
        let l = ch[0], r = buf.format.channelCount > 1 ? ch[1] : ch[0]
        lock.withLock { let a = Analyzer(sampleRate: rate); configure?(a); _analyzer = a }
        guard frames > 0 else { status = .failed("The audio file is empty"); return }
        startAnalysis()
        status = .listening(url.lastPathComponent, rate)
        let ring = self.ring
        var pos = 0
        let chunk = max(1, Int(rate / 100))
        fileWorker = CaptureWorker(label: "kipimo.file", interval: Double(chunk) / rate) {
            // Keep the PCM buffer alive as long as its channel pointers can be used.
            withExtendedLifetime(buf) {
                var remaining = chunk
                while remaining > 0 {
                    let n = min(remaining, frames - pos)
                    kp_ring_write_planar(ring, l + pos, r + pos, n)
                    remaining -= n; pos += n
                    if pos == frames { pos = 0 }
                }
            }
        }
    }

    /// Silence handling (CPU, 2026-12-05): "All Mac sound" listens around the clock, and analysing digital silence
    /// cost ~6 % of a core. After `quietAfter` seconds below −120 dBFS the meters have settled (momentary, short-term,
    /// VU and spectrum fall to their floor; silence never counts towards integrated loudness or LRA, it's below the
    /// −70 LUFS gate), so blocks are skipped and the worker checks 20 times a second instead of 250 until sound returns.
    private static let quietAfter = 5.0, silenceFloor: Float = 1e-6
    private var silentFrames = 0, idle = false

    private func startAnalysis() {
        silentFrames = 0; idle = false
        analysisWorker = CaptureWorker(label: "kipimo.analysis", interval: 0.004) { [weak self] in
            self?.drainAudio()
        }
    }

    private func drainAudio() {
        // Bounded work lets stop/source changes finish promptly, even if the ring was full.
        let maxFrames = 2048
        withUnsafeTemporaryAllocation(of: Float.self, capacity: maxFrames * 2) { buf in
            for _ in 0..<8 {
                let n = kp_ring_read(ring, buf.baseAddress!, maxFrames)
                if n == 0 { break }
                guard let a = analyzer else { continue }
                var peak: Float = 0
                for i in 0..<(n * 2) { peak = max(peak, abs(buf[i])) }
                if peak < Self.silenceFloor {
                    silentFrames += n
                    if Double(silentFrames) > Self.quietAfter * a.sampleRate {
                        if !idle { idle = true; analysisWorker?.setInterval(0.05, leeway: .milliseconds(20)) }
                    } else { a.process(buf.baseAddress!, frames: n) }
                } else {
                    silentFrames = 0
                    if idle { idle = false; analysisWorker?.setInterval(0.004, leeway: .milliseconds(1)) }
                    a.process(buf.baseAddress!, frames: n)
                }
                let now = Date()
                lock.withLock {
                    _lastAudio = now
                    if peak > 1e-4 { _lastLoud = now }
                }
            }
        }
    }
}
