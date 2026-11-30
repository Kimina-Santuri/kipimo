import AppKit
import Darwin

/// Live's song position, sent by the Kipimo helper script inside Live (LiveHelper/Kipimo) over UDP on this Mac.
/// Messages come about every 50–100 ms; between them the position is extrapolated from the tempo.
final class LiveSync {
    static let shared = LiveSync()
    static let port: UInt16 = 47811

    struct State {
        var beat = 0.0, bpm = 120.0, num = 4, den = 4, playing = false
        var received = Date.distantPast
    }
    private let lock = NSLock()
    private var state = State()
    private var started = false
    /// Song origin: beat ≈ origin + t · bpm / 60 (t = seconds since 2001). Live's position is accurate when it's sent,
    /// but many messages leave late (up to ~60 ms, measured 2026-11-30), which makes them read *behind*. So the
    /// estimate is the highest origin seen over the last 1.5 s (the promptest message). A tempo change, start/stop
    /// or a jump of more than 250 ms (seek, loop) starts again.
    private var origin: Double?
    private var cueList: [(beat: Double, name: String)] = []
    private var latency: (ms: Double, at: Date)?
    /// The set's plugin delay (Live's delay compensation), ms; nil when the helper doesn't report it.
    var latencyMs: Double? {
        lock.withLock { latency.flatMap { Date().timeIntervalSince($0.at) < 5 ? $0.ms : nil } }
    }
    /// Live's locators (position in beats, name), sorted.
    var cues: [(beat: Double, name: String)] { lock.withLock { cueList } }
    private var recent: [(t: Double, o: Double)] = []

    /// Beats (quarter notes) since the song start, right now; nil when the helper hasn't spoken for 2 s.
    func now() -> State? {
        let (s, o) = lock.withLock { (state, origin) }
        let age = Date().timeIntervalSince(s.received)
        guard age < 2 else { return nil }
        var out = s
        if s.playing, let o { out.beat = o + Date().timeIntervalSinceReferenceDate * s.bpm / 60 }
        return out
    }

    private func smooth(_ s: State) {
        let t = s.received.timeIntervalSinceReferenceDate
        let o = s.beat - t * s.bpm / 60
        let old = state
        let jump = !s.playing || !old.playing || abs(old.bpm - s.bpm) > 0.001 || origin.map { abs(o - $0) * 60 / s.bpm > 0.25 } ?? true
        if jump { recent.removeAll() }
        recent.append((t, o))
        recent.removeAll { $0.t < t - 1.5 }
        origin = recent.map(\.o).max()
    }

    var connected: Bool { now() != nil }

    func start() {
        guard !started else { return }
        started = true
        let t = Thread { [weak self] in self?.listen() }
        t.name = "kipimo.livesync"; t.qualityOfService = .userInitiated
        t.start()
    }

    private func listen() {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = LiveSync.port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { close(fd); return }
        var buf = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { continue }
            guard let obj = try? JSONSerialization.jsonObject(with: Data(buf[0..<n])) as? [String: Any] else { continue }
            if let ms = (obj["latency"] as? NSNumber)?.doubleValue {
                let known = (obj["known"] as? Int ?? 0) != 0
                lock.withLock { latency = known ? (ms, Date()) : nil }
                if logging { log(String(format: "latency %.1f ms (tracks %.1f, master %.1f) known=%d", ms,
                                        (obj["tracks"] as? NSNumber)?.doubleValue ?? 0, (obj["master"] as? NSNumber)?.doubleValue ?? 0, known ? 1 : 0)) }
                continue
            }
            if let list = obj["cues"] as? [[Any]] {
                let parsed = list.compactMap { c -> (beat: Double, name: String)? in
                    guard c.count >= 2, let b = (c[0] as? NSNumber)?.doubleValue else { return nil }
                    return (b, (c[1] as? String) ?? "")
                }.sorted { $0.beat < $1.beat }
                lock.withLock { cueList = parsed }
                continue
            }
            guard let beat = obj["beat"] as? Double, let bpm = obj["bpm"] as? Double else { continue }
            let s = State(beat: beat, bpm: max(20, bpm), num: max(1, obj["num"] as? Int ?? 4), den: max(1, obj["den"] as? Int ?? 4),
                          playing: (obj["play"] as? Int ?? 0) != 0, received: Date())
            lock.withLock { smooth(s); state = s }
            if logging { log(String(format: "%.4f beat=%.4f bpm=%.3f play=%d", Date().timeIntervalSince1970, s.beat, s.bpm, s.playing ? 1 : 0)) }
        }
    }

    // MARK: diagnostics (`defaults write ke.co.kimina.kipimo syncLog -bool true`, then ~/Library/Logs/Kipimo-sync.log)

    private let logging = UserDefaults.standard.bool(forKey: "syncLog")
    private var logHandle: FileHandle?
    func log(_ line: String) {
        if logHandle == nil {
            let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Kipimo-sync.log")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            logHandle = try? FileHandle(forWritingTo: url)
        }
        logHandle?.write((line + "\n").data(using: .utf8)!)
    }
    var isLogging: Bool { logging }

    // MARK: helper install

    static var installedURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Ableton/User Library/Remote Scripts/Kipimo")
    }

    /// Copies the helper from the app bundle into Live's User Library. Returns an error message, or nil.
    static func installHelper() -> String? {
        guard let src = Bundle.main.url(forResource: "Kipimo", withExtension: nil, subdirectory: "LiveHelper") else {
            return "The helper isn't inside this copy of Kipimo."
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: installedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: installedURL.path) { try fm.removeItem(at: installedURL) }
            try fm.copyItem(at: src, to: installedURL)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
