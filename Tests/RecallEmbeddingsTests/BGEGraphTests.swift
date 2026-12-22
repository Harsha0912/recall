import Accelerate
import CoreML
import Embeddings
import Foundation
import RecallTestSupport
import Safetensors
import Testing

@testable import RecallEmbeddings

struct BGEGraphTests {
    @available(macOS 26, *)
    @Test func checksAttentionLayoutEvenWhenWeightShapesMatch() {
        var config = Bert.ModelConfig(
            modelType: "bert",
            numHiddenLayers: 12,
            numAttentionHeads: 12,
            hiddenSize: 384,
            intermediateSize: 1_536,
            maxPositionEmbeddings: 512
        )
        #expect(BGEGraph.supports(config))
        config.numAttentionHeads = 6
        #expect(!BGEGraph.supports(config))
    }

    @available(macOS 26, *)
    @Test func rejectsWeightsForADifferentArchitecture() throws {
        let folder = temporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Safetensors.write(
            [
                "embeddings.position_embeddings.weight": MLShapedArray<Float>(
                    scalars: [1],
                    shape: [1, 1]
                )
            ],
            to: folder.appendingPathComponent("model.safetensors")
        )
        #expect(throws: Safetensors.Error.self) { try BGEGraph(folder: folder) }
    }

    @available(macOS 26, *)
    @Test func mappedWeightsGiveExactlyTheVectorsThatCopiedWeightsGive() async throws {
        let folder = temporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try GeneratedBGE.write(to: folder.appendingPathComponent("model.safetensors"))
        let copied = try BGEGraph(folder: folder, copiesLayers: true)
        let mapped = try BGEGraph(folder: folder)
        for count in Array(2...20) + [31, 32, 33, 64, 127, 128, 300, 511, 512] {
            let tokens = (0..<count).map { Int32(($0 * 7_919 + count) % 30_522) }
            let expected = try await copied.encode(tokens)
            let actual = try await mapped.encode(tokens)
            #expect(actual.map(\.bitPattern) == expected.map(\.bitPattern), "\(count) tokens")
        }
    }

    @available(macOS 26, *)
    @Test(
        .enabled(
            if: ProcessInfo.processInfo.environment["RECALL_LIVE_EMBEDDINGS"] == "1"
                && ProcessInfo.processInfo.environment["RECALL_MODELS_DIR"] != nil
        )
    )
    func matchesTheExistingIndexAcrossSequenceLengths() async throws {
        let root = try #require(ProcessInfo.processInfo.environment["RECALL_MODELS_DIR"])
        let folder = ModelFolder(root: URL(fileURLWithPath: root)) { _ in
            throw CocoaError(.fileNoSuchFile)
        }
        let model = EmbeddingModel.bgeSmallEnglish
        let url = folder.url(for: model)
        let graph = try BGEGraph(folder: url)
        let copied = try BGEGraph(folder: url, copiesLayers: true)
        for invalid: [Int32] in [[], [-1], [30_522], Array(repeating: 1, count: 513)] {
            await #expect(throws: BNNSGraph.Error.self) { try await graph.encode(invalid) }
        }
        #expect(try await graph.encode([30_521]).count == model.dimensions)
        for count in 2...512 {
            let tokens = (0..<count).map { Int32(($0 * 7_919 + count) % 30_522) }
            let expected = try await copied.encode(tokens)
            let actual = try await graph.encode(tokens)
            #expect(actual == expected, "\(count) tokens")
        }
        let reference = try await Bert.loadModelBundle(from: url)
        let engine = HuggingFaceEmbeddingEngine(model: model, folder: folder)
        let options = EncodeOptions(
            maxLength: 512,
            postProcess: .clsTokenPool(normalize: false),
            computePolicy: MLComputePolicy(.cpuOnly)
        )
        let cases: [(String, EmbeddingPurpose)] = [
            ("", .document),
            ("Notes | Trip\nTuesday flight to New York", .document),
            ("会議の議事録を確認する 🛫 café", .query),
            (String(repeating: "hello ", count: 509), .document),
            (String(repeating: "hello ", count: 510), .document),
            (String(repeating: "hello ", count: 511), .document),
            ("when does my plane leave", .query),
        ]
        for (text, purpose) in cases {
            let input = purpose == .query ? model.queryPrefix + text : text
            let expected = try reference.encode(input, options: options)
            let values = await expected.cast(to: Float.self).shapedArray(of: Float.self).scalars
            let baseline = VectorMath.normalized(values)
            let tokens = try reference.tokenizer.tokenizeText(input, maxLength: 512)
            let compiled = try await graph.encode(tokens)
            #expect(try await copied.encode(tokens) == compiled)
            let actual = try await engine.embed([text], as: purpose)
            try #require(actual.count == 1)
            let result = actual[0]
            try #require(result.count == model.dimensions)
            #expect(result == VectorMath.normalized(compiled))
            #expect(zip(result, baseline).allSatisfy { abs($0 - $1) < 0.00001 })
            #expect(VectorMath.dot(result, baseline) > 0.99999)
        }
    }
}
