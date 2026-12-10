import CoreML
import Embeddings
import Foundation
import Testing

@testable import RecallEmbeddings

private let faultCase = ProcessInfo.processInfo.environment["RECALL_LIVE_FAULT_CASE"]

@Suite(
    .enabled(
        if: faultCase != nil && ProcessInfo.processInfo.environment["RECALL_LIVE_EMBEDDINGS"] == "1"
    )
)
struct LiveEngineFaultTests {
    @available(macOS 15.0, *)
    @Test func runTheNamedCaseThroughTheLibraryBatchPath() async throws {
        let name = try #require(faultCase)
        let batch = try #require(FaultCases.all[name], "unknown case \(name)")
        let folder = ModelFolder.standard().url(for: .bgeSmallEnglish)
        let bundle = try await Bert.loadModelBundle(from: folder)
        let options = EncodeOptions(
            maxLength: 512,
            postProcess: .clsTokenPool(normalize: false),
            computePolicy: MLComputePolicy(.cpuOnly)
        )
        let rounds = name.hasPrefix("concurrent") ? 4 : 1
        try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<rounds {
                group.addTask {
                    let tensor = try bundle.batchEncode(batch, options: options)
                    return await tensor.cast(to: Float.self).shapedArray(of: Float.self).scalars
                        .count
                }
            }
            for try await count in group {
                #expect(count == batch.count * 384)
            }
        }
    }

    @available(macOS 15.0, *)
    @Test func sweepEverySequenceLength() async throws {
        let name = try #require(faultCase)
        guard name.hasPrefix("sweep") else { return }
        let folder = ModelFolder.standard().url(for: .bgeSmallEnglish)
        let bundle = try await Bert.loadModelBundle(from: folder)
        let options = EncodeOptions(
            maxLength: 512,
            postProcess: .clsTokenPool(normalize: false),
            computePolicy: MLComputePolicy(.cpuOnly)
        )
        let unit = name == "sweep-long-words" ? "x7Qzk" : "a"
        for length in 1...520 {
            FileHandle.standardError.write(Data("sweep length \(length)\n".utf8))
            let text = Array(repeating: unit, count: length).joined(separator: " ")
            let tensor = try bundle.batchEncode([text], options: options)
            _ = await tensor.cast(to: Float.self).shapedArray(of: Float.self).scalars.count
        }
    }

    @available(macOS 15.0, *)
    @Test func runTheNamedCaseThroughTheEngine() async throws {
        let name = try #require(faultCase)
        let batch = try #require(FaultCases.all[name])
        let light = ProcessInfo.processInfo.environment["RECALL_LIVE_FAULT_TIER"] == "light"
        let engine = HuggingFaceEmbeddingEngine(
            model: light ? .potionBase8M : .bgeSmallEnglish,
            folder: .standard()
        )
        let vectors = try await engine.embed(batch, as: .document)
        #expect(vectors.count == batch.count)
    }
}

enum FaultCases {
    static func words(_ count: Int) -> String {
        Array(repeating: "a", count: count).joined(separator: " ")
    }

    static func characters(_ count: Int) -> String {
        String((0..<count).map { index in index % 6 == 5 ? " " : "e" })
    }

    static let longRunLine =
        "Open https://example.com/" + String(repeating: "aZ3kQ9", count: 18) + "?ref=1 now"

    static let all: [String: [String]] = [
        "empty": [""],
        "whitespace": [" \n\t "],
        "chars-1": [characters(1)],
        "chars-10": [characters(10)],
        "chars-511": [characters(511)],
        "chars-512": [characters(512)],
        "chars-513": [characters(513)],
        "chars-2000": [characters(2_000)],
        "chars-50000": [characters(50_000)],
        "tokens-510": [words(510)],
        "tokens-511": [words(511)],
        "tokens-512": [words(512)],
        "tokens-513": [words(513)],
        "tokens-2000": [words(2_000)],
        "emoji": [String(repeating: "👩‍👩‍👧‍👦🙂🏳️‍🌈 ", count: 200)],
        "combining": [String(repeating: "e\u{301}\u{302}\u{303} ", count: 300)],
        "cjk-1200": [String(repeating: "会議の議事録を確認する", count: 110)],
        "no-spaces-10000": [String(repeating: "x7Qz", count: 2_500)],
        "mixed-2": ["Notes | Title", words(2_000)],
        "mixed-16": (0..<16).map { $0.isMultiple(of: 2) ? "short \($0)" : words(600) },
        "full-16": Array(repeating: words(600), count: 16),
        "header-only": ["Finder | "],
        "concurrent-short": ["budget review on thursday"],
        "concurrent-long": [words(600)],
        "long-run-150": [longRunLine],
        "long-run-moment": ["Safari | Untitled\n" + longRunLine + "\n" + characters(230)],
        "long-run-16": Array(repeating: "Safari | Untitled\n" + longRunLine, count: 16),
        "sweep-words": [],
        "sweep-long-words": [],
    ]
}
