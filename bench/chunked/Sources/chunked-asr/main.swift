import FluidAudio
import Foundation
import WhisperKit

struct ChunkResult: Codable {
    let start: Double
    let end: Double
    let seconds: Double
    let text: String
}

struct Output: Codable {
    let engine: String
    let loadSeconds: Double
    let chunks: [ChunkResult]
}

protocol Transcriber {
    func transcribe(_ samples: [Float]) async throws -> String
}

struct ParakeetTranscriber: Transcriber {
    let manager: AsrManager

    static func load(version: AsrModelVersion, folder: URL) async throws -> ParakeetTranscriber {
        let models = try await AsrModels.load(from: folder, version: version)
        let config = ASRConfig(
            tdtConfig: TdtConfig(blankId: version.blankId),
            encoderHiddenSize: version.encoderHiddenSize
        )
        let manager = AsrManager(config: config)
        try await manager.loadModels(models)
        return ParakeetTranscriber(manager: manager)
    }

    func transcribe(_ samples: [Float]) async throws -> String {
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        return try await manager.transcribe(samples, decoderState: &state).text
    }
}

struct WhisperKitTranscriber: Transcriber {
    let whisper: WhisperKit

    static func load(folder: URL, tokenizerFolder: URL) async throws -> WhisperKitTranscriber {
        let config = WhisperKitConfig(
            modelFolder: folder.path,
            tokenizerFolder: tokenizerFolder,
            verbose: false,
            logLevel: .error,
            load: true,
            download: false
        )
        return WhisperKitTranscriber(whisper: try await WhisperKit(config))
    }

    func transcribe(_ samples: [Float]) async throws -> String {
        let options = DecodingOptions(
            verbose: false, task: .transcribe, language: "en", skipSpecialTokens: true)
        let results = try await whisper.transcribe(audioArray: samples, decodeOptions: options)
        return results.map(\.text).joined(separator: " ")
    }
}

func readChunks(_ path: String) throws -> [(Double, Double)] {
    try String(contentsOfFile: path, encoding: .utf8)
        .split(separator: "\n")
        .map { line in
            let fields = line.split(separator: "\t").compactMap { Double($0) }
            return (fields[0], fields[1])
        }
}

let arguments = CommandLine.arguments
guard arguments.count == 6 else {
    FileHandle.standardError.write(
        "usage: chunked-asr <engine> <model folder> <input.wav> <chunks.tsv> <output.json>\n"
            .data(using: .utf8)!)
    exit(2)
}
let engine = arguments[1]
let modelFolder = URL(fileURLWithPath: arguments[2])
let chunks = try readChunks(arguments[4])
let samples = try AudioConverter().resampleAudioFile(URL(fileURLWithPath: arguments[3]))
let sampleRate = 16_000.0

let loadStart = Date()
let transcriber: any Transcriber
switch engine {
case "fluidaudio-v2":
    transcriber = try await ParakeetTranscriber.load(version: .v2, folder: modelFolder)
case "fluidaudio-v3":
    transcriber = try await ParakeetTranscriber.load(version: .v3, folder: modelFolder)
case "whisperkit":
    let tokenizerFolder = modelFolder.deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    transcriber = try await WhisperKitTranscriber.load(
        folder: modelFolder, tokenizerFolder: tokenizerFolder)
default:
    FileHandle.standardError.write("unknown engine \(engine)\n".data(using: .utf8)!)
    exit(2)
}
let loadSeconds = Date().timeIntervalSince(loadStart)

func slice(_ start: Double, _ end: Double) -> [Float] {
    let first = min(samples.count, Int(start * sampleRate))
    let last = min(samples.count, Int(end * sampleRate))
    return Array(samples[first..<last])
}

if let (start, end) = chunks.first {
    _ = try? await transcriber.transcribe(slice(start, end))
}

var results: [ChunkResult] = []
for (start, end) in chunks {
    let begin = Date()
    var text = ""
    do {
        text = try await transcriber.transcribe(slice(start, end))
    } catch {
        FileHandle.standardError.write("chunk \(start)-\(end) failed: \(error)\n".data(using: .utf8)!)
    }
    results.append(
        ChunkResult(start: start, end: end, seconds: Date().timeIntervalSince(begin), text: text))
}

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted]
let output = Output(engine: engine, loadSeconds: loadSeconds, chunks: results)
try encoder.encode(output).write(to: URL(fileURLWithPath: arguments[5]))
