import Foundation

/// A fake engine for tests: no model, no download, same output every run.
///
/// Each word is lowercased and hashed into one of `dimensions` slots. Texts
/// that share words point the same way, so tests can check ranking and
/// indexing without a real model. It does not understand meaning:
/// "plane" and "flight" have nothing in common here.
public struct HashingEmbeddingEngine: EmbeddingEngine {
    public let modelID: String
    public let dimensions: Int
    public let maxCharacters: Int

    public init(modelID: String = "hashing-test", dimensions: Int = 64, maxCharacters: Int = 200) {
        self.modelID = modelID
        self.dimensions = dimensions
        self.maxCharacters = maxCharacters
    }

    public func prepare() async throws {}

    public func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        texts.map(vector)
    }

    private func vector(for text: String) -> [Float] {
        var vector = [Float](repeating: 0, count: dimensions)
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        for word in words {
            vector[Int(Self.stableHash(word) % UInt64(dimensions))] += 1
        }
        return VectorMath.normalized(vector)
    }

    /// FNV-1a. Swift's own `hashValue` changes on every launch, which would
    /// make the fake give different vectors in each test run.
    private static func stableHash(_ word: Substring) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in word.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
