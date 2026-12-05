import RecallCore

public struct EmbeddingModel: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case model2Vec
        case bert
    }

    public struct File: Equatable, Sendable {
        public var path: String
        public var sha256: String
        public var bytes: Int

        public init(path: String, sha256: String, bytes: Int) {
            self.path = path
            self.sha256 = sha256
            self.bytes = bytes
        }
    }

    public var kind: Kind
    public var repository: String
    public var revision: String
    public var files: [File]
    public var dimensions: Int
    public var maxCharacters: Int
    public var queryPrefix: String

    public var id: String {
        "\(repository)@\(revision.prefix(8))"
    }

    public var downloadBytes: Int {
        files.reduce(0) { $0 + $1.bytes }
    }

    public static func forTier(_ tier: HardwareTier) -> EmbeddingModel {
        switch tier {
        case .light: .potionBase8M
        case .heavy: .bgeSmallEnglish
        }
    }
}
