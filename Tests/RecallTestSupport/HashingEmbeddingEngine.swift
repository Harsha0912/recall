import Foundation
import RecallEmbeddings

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

    private static func stableHash(_ word: Substring) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in word.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
