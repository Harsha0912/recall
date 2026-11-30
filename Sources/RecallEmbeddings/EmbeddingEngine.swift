/// Whether a text is something a person typed into search or something we
/// saved. Some models want a different prefix on each side, so the engine
/// needs to know.
public enum EmbeddingPurpose: String, Codable, Sendable {
    case query
    case document
}

/// Turns text into vectors whose directions say what the text means, so
/// "plane to New York" lands near "SFO to JFK" even with no shared word.
///
/// There is one real engine per hardware tier, and a hashing fake for tests.
/// The rest of Recall only talks to this protocol, so CI never loads a model.
public protocol EmbeddingEngine: Sendable {
    /// A name that changes whenever the vectors change, such as the model
    /// and its revision. Vectors from two models cannot be compared, so the
    /// database stores this next to every vector.
    var modelID: String { get }

    /// How many numbers are in each vector.
    var dimensions: Int { get }

    /// The longest text, in characters, worth passing in one piece. Longer
    /// text is cut into chunks first (see `TextChunker`).
    var maxCharacters: Int { get }

    /// Loads the model, downloading it the first time. Slow once, so the
    /// indexer calls it in the background. Calling it again does nothing.
    func prepare() async throws

    /// One vector per text, in the same order. Vectors have length 1, so the
    /// dot product of two vectors is their cosine similarity.
    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]]
}
