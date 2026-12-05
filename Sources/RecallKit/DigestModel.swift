import Foundation
import RecallCore
import RecallEmbeddings

public struct DigestModel: Equatable, Sendable {
    public var repository: String
    public var revision: String
    public var file: EmbeddingModel.File
    public var contextTokens: Int
    public var budget: DigestBudget

    public var id: String { "\(repository)/\(file.path)@\(revision.prefix(8))" }

    public var downloadBytes: Int { file.bytes }

    public func fileURL(in folder: ModelFolder) -> URL {
        folder.url(repository: repository, revision: revision).appendingPathComponent(file.path)
    }

    public func isDownloaded(in folder: ModelFolder) -> Bool {
        folder.isDownloaded(repository: repository, revision: revision)
    }

    @discardableResult
    public func download(into folder: ModelFolder) async throws -> URL {
        try await folder.download(repository: repository, revision: revision, files: [file])
        return fileURL(in: folder)
    }

    public static let standard = DigestModel(
        repository: "Qwen/Qwen3-8B-GGUF",
        revision: "7c41481f57cb95916b40956ab2f0b139b296d974",
        file: EmbeddingModel.File(
            path: "Qwen3-8B-Q4_K_M.gguf",
            sha256: "d98cdcbd03e17ce47681435b5150e34c1417f50b5c0019dd560e4882c5745785",
            bytes: 5_027_783_488
        ),
        contextTokens: 12_288,
        budget: DigestBudget(maxInputTokens: 48_000, chunkTokens: 8_000, answerTokens: 1_000)
    )
}
