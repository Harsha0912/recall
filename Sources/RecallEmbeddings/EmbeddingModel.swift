import RecallCore

/// One open embedding model on Hugging Face, pinned to an exact commit, with
/// the checksum of every file we download.
///
/// Pinning means the model cannot change under us: a new upload on Hugging
/// Face gets a new commit, and our download URLs still point at the old one.
/// The checksums catch a broken or swapped download.
public struct EmbeddingModel: Equatable, Sendable {
    /// How the model turns tokens into a vector. Each kind has its own engine.
    public enum Kind: Equatable, Sendable {
        /// A static model: one learned vector per token, averaged. No neural
        /// network runs at search time, so it is fast and small.
        case model2Vec
        /// A BERT transformer that reads the whole chunk, pooled from the
        /// first token.
        case bert
    }

    /// One file of the model and what it must hash to.
    public struct File: Equatable, Sendable {
        public var path: String
        public var sha256: String
        public var bytes: Int
    }

    public var kind: Kind
    /// The Hugging Face repository, such as `BAAI/bge-small-en-v1.5`.
    public var repository: String
    /// The commit to download from.
    public var revision: String
    public var files: [File]
    public var dimensions: Int
    /// The longest chunk, in characters, we pass to the model in one piece.
    public var maxCharacters: Int
    /// Text put in front of every search query, if the model was trained
    /// with one. BGE models find passages better with it.
    public var queryPrefix: String

    /// The name stored next to every vector. It changes with the revision,
    /// so vectors from an older download are re-made instead of mixed in.
    public var id: String {
        "\(repository)@\(revision.prefix(8))"
    }

    /// The total download size, for the "downloading 31 MB" line.
    public var downloadBytes: Int {
        files.reduce(0) { $0 + $1.bytes }
    }

    /// The model for each tier. DECISIONS.md has the measurements behind
    /// the choice.
    public static func forTier(_ tier: HardwareTier) -> EmbeddingModel {
        switch tier {
        case .light: .potionBase8M
        case .heavy: .bgeSmallEnglish
        }
    }
}
