public enum EmbeddingPurpose: String, Codable, Sendable {
    case query
    case document
}

public protocol EmbeddingEngine: Sendable {
    var modelID: String { get }

    var dimensions: Int { get }

    var maxCharacters: Int { get }

    func prepare() async throws

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]]

    func stop() async
}

extension EmbeddingEngine {
    public func stop() async {}
}
