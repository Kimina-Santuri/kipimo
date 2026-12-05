import AVFoundation
import Foundation
import KipimoCore

func usage() -> Never {
    print("""
    kipimo selftest        check the meters against EBU reference signals
    kipimo analyze FILE    loudness, true peak, LRA and stereo of an audio file (WAV, AIFF, MP3...)
    """)
    exit(2)
}

func fmt(_ v: Double, _ unit: String) -> String { v.isFinite ? String(format: "%.1f %@", v, unit) : "–" }

let args = CommandLine.arguments
guard args.count >= 2 else { usage() }
switch args[1] {
case "icon":
    guard args.count >= 3 else { usage() }
    drawIcon(to: args[2])
case "selftest":
    exit(SelfTest.runAll() ? 0 : 1)
case "analyze":
    guard args.count >= 3 else { usage() }
    let url = URL(fileURLWithPath: args[2])
    do {
        let file = try AVAudioFile(forReading: url)
        let fmtIn = file.processingFormat
        let analyzer = Analyzer(sampleRate: fmtIn.sampleRate)
        let chunk: AVAudioFrameCount = 8192
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmtIn, frameCapacity: chunk) else { exit(1) }
        var inter = [Float](repeating: 0, count: Int(chunk) * 2)
        while file.framePosition < file.length {
            try file.read(into: buf, frameCount: chunk)
            let n = Int(buf.frameLength)
            if n == 0 { break }
            let ch = Int(fmtIn.channelCount)
            let data = buf.floatChannelData!
            for i in 0..<n {
                inter[2 * i] = data[0][i]
                inter[2 * i + 1] = ch > 1 ? data[1][i] : data[0][i]
            }
            inter.withUnsafeBufferPointer { analyzer.process($0.baseAddress!, frames: n) }
        }
        analyzer.finish()
        let s = analyzer.snapshot()
        print("File:         \(url.lastPathComponent)  (\(Int(fmtIn.sampleRate)) Hz, \(String(format: "%.1f", s.measuredSeconds)) s)")
        print("Integrated:   \(fmt(s.integrated, "LUFS"))")
        print("Max short:    \(fmt(s.maxShortTerm, "LUFS"))   max momentary: \(fmt(s.maxMomentary, "LUFS"))")
        print("LRA:          \(String(format: "%.1f", s.loudnessRange)) LU")
        print("True peak:    \(fmt(s.truePeakMax, "dBTP"))")
        print("PLR:          \(s.integrated.isFinite ? String(format: "%.1f LU", s.truePeakMax - s.integrated) : "–")")
    } catch {
        print("Can't read \(url.path): \(error.localizedDescription)")
        exit(1)
    }
default:
    usage()
}
