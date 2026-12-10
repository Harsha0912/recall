// swift-tools-version: 6.0
// A small command line tool for the chunked (live-like) speech-to-text test.
// It loads one model once, then transcribes a list of audio chunks in order
// and times each chunk. See chunked.py, which builds the chunk list and turns
// the timings into latency numbers.
//
// The two engines are pinned to the same versions the rest of the benchmark
// uses: FluidAudio v0.18.3 (built from source by engines/fluidaudio.sh) and
// WhisperKit v1.1.1 (the version of the Homebrew whisperkit-cli).
import PackageDescription

let package = Package(
    name: "chunked-asr",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.3"),
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", exact: "1.1.1"),
    ],
    targets: [
        .executableTarget(
            name: "chunked-asr",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "WhisperKit", package: "WhisperKit"),
            ]
        )
    ]
)
