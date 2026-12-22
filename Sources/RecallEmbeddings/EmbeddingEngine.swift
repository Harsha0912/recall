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

    func knownWords(_ words: [String]) async throws -> Set<String>?

    func stop() async
}

extension EmbeddingEngine {
    public func knownWords(_ words: [String]) async throws -> Set<String>? { nil }

    public func stop() async {}
}
