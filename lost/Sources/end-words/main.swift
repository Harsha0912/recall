import FluidAudio
import Foundation

struct Word: Codable {
    let text: String
    let start: Double
    let end: Double
    let sure: Float
    let tokens: [Float]
    let marks: [Bool]
}

struct Window: Codable {
    let start: Double
    let end: Double
    let text: String
}

final class Windows: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Int: Window] = [:]

    func add(_ index: Int, _ window: Window) {
        lock.withLock { all[index] = window }
    }

    func take() -> [Window] {
        lock.withLock {
            defer { all = [:] }
            return all.sorted { $0.key < $1.key }.map(\.value)
        }
    }
}

func processorTime() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1_000
        + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000
}

struct Heard: Codable {
    let windows: [Window]
    let words: [Word]
    let text: String
    let milliseconds: Double
    let processor: Double
}

setvbuf(stdout, nil, _IOLBF, 0)
let version: AsrModelVersion = CommandLine.arguments.last == "multilingual" ? .v3 : .v2
let models = try await AsrModels.downloadAndLoad(version: version)
let manager = AsrManager(
    config: ASRConfig(
        tdtConfig: TdtConfig(blankId: version.blankId),
        encoderHiddenSize: version.encoderHiddenSize
    )
)
try await manager.loadModels(models)
let windows = Windows()
await manager.setWindowHandler { [windows] one in
    windows.add(one.index, Window(start: one.startSeconds, end: one.endSeconds, text: one.text))
}
print("\nREADY")

while let path = readLine() {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    let processor = processorTime()
    let began = ContinuousClock.now
    var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
    let result = try await manager.transcribe(samples, decoderState: &state)
    let took = (ContinuousClock.now - began) / .milliseconds(1)
    let tokens = result.tokenTimings ?? []
    var parts: [[TokenTiming]] = []
    for token in tokens where !["", "<blank>", "<pad>"].contains(token.token) {
        if parts.isEmpty || isWordBoundary(token.token) {
            parts.append([token])
        } else {
            parts[parts.count - 1].append(token)
        }
    }
    let words = parts.flatMap { part in
        buildWordTimings(from: part).map { word in
            Word(
                text: word.word,
                start: word.startTime,
                end: word.endTime,
                sure: part.reduce(Float(0)) { $0 + $1.confidence } / Float(part.count),
                tokens: part.map(\.confidence),
                marks: part.map { !$0.token.contains { $0.isLetter || $0.isNumber } }
            )
        }
    }
    guard words.map(\.text) == buildWordTimings(from: tokens).map(\.word) else {
        fatalError("the words were cut differently")
    }
    let heard = Heard(windows: windows.take(), words: words, text: result.text, milliseconds: took,
        processor: processorTime() - processor)
    print("\nHEARD " + String(decoding: try JSONEncoder().encode(heard), as: UTF8.self))
}
