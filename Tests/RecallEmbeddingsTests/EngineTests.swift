import RecallCore
import RecallTestSupport
import Testing

@testable import RecallEmbeddings

@Test func hashingEngineIsDeterministicAndNormalized() async throws {
    let engine = HashingEmbeddingEngine(dimensions: 32)

    let first = try await engine.embed(["Budget review on Thursday"], as: .document)
    let second = try await engine.embed(["budget REVIEW on thursday!"], as: .query)

    #expect(first == second)
    #expect(abs(VectorMath.dot(first[0], first[0]) - 1) < 0.0001)
}

@Test func hashingEngineRanksSharedWordsHigher() async throws {
    let engine = HashingEmbeddingEngine()
    let vectors = try await engine.embed(
        ["dentist appointment tuesday", "dentist on tuesday", "banana bread recipe"],
        as: .document
    )

    let close = VectorMath.dot(vectors[0], vectors[1])
    let far = VectorMath.dot(vectors[0], vectors[2])

    #expect(close > far)
}

@Test func zeroVectorStaysZero() {
    #expect(VectorMath.normalized([0, 0, 0]) == [0, 0, 0])
    #expect(VectorMath.normalized([3, 4]) == [0.6, 0.8])
}

@Test func eachTierHasItsOwnPinnedModel() {
    let light = EmbeddingModel.forTier(.light)
    let heavy = EmbeddingModel.forTier(.heavy)

    #expect(light == .potionBase8M)
    #expect(heavy == .bgeSmallEnglish)
    #expect(light.id != heavy.id)
    for model in [light, heavy] {
        #expect(model.revision.count == 40, "pin a full commit hash")
        #expect(model.files.allSatisfy { $0.sha256.count == 64 })
        #expect(model.files.contains { $0.path == "tokenizer_config.json" })
    }
}

@Test func installedEngineNeedsTheModelOnDisk() throws {
    let folder = ModelFolder(root: temporaryFolder()) { _ in throw ModelDownloadError.badAddress("")
    }

    #expect(EmbeddingEngines.installedEngine(for: .light, folder: folder) == nil)
    #expect(
        EmbeddingEngines.unavailableReason(for: .light, folder: folder).contains("not downloaded")
    )
}
