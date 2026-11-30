// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Kipimo",
    platforms: [.macOS("14.2")],  // Core Audio process taps start at 14.2
    targets: [
        // Lock-free single-producer/single-consumer sample ring (C, so the audio thread never allocates).
        .target(name: "KipimoRing", path: "Sources/KipimoRing"),
        // Meters: loudness (BS.1770 / EBU R128), true peak, VU, spectrum, stereo, scope. No UI, no Core Audio.
        .target(name: "KipimoCore", path: "Sources/KipimoCore", linkerSettings: [.linkedFramework("Accelerate")]),
        // Command line: `kipimo selftest`, `kipimo analyze FILE`.
        .executableTarget(name: "kipimo", dependencies: ["KipimoCore"], path: "Sources/kipimo"),
        // The bar app (scripts/build.sh wraps it into build/Kipimo.app).
        .executableTarget(name: "KipimoApp", dependencies: ["KipimoCore", "KipimoRing"], path: "Sources/KipimoApp"),
    ]
)
