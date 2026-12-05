import Foundation
import RecallCore
import RecallEmbeddings

public struct DigestModel: Equatable, Sendable {
    public var repository: String
    public var revision: String
    public var file: EmbeddingModel.File
    public var contextTokens: Int
    public var chunkTokens: Int
    public var maxInputTokens: Int
    public var answerTokens: Int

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

    public static func forTier(_ tier: HardwareTier) -> DigestModel {
        switch tier {
        case .light: .qwen3Small
        case .heavy: .qwen3Medium
        }
    }

    public static let qwen3Small = DigestModel(
        repository: "Qwen/Qwen3-1.7B-GGUF",
        revision: "90862c4b9d2787eaed51d12237eafdfe7c5f6077",
        file: EmbeddingModel.File(
            path: "Qwen3-1.7B-Q8_0.gguf",
            sha256: "061b54daade076b5d3362dac252678d17da8c68f07560be70818cace6590cb1a",
            bytes: 1_834_426_016
        ),
        contextTokens: 8_192,
        chunkTokens: 5_000,
        maxInputTokens: 40_000,
        answerTokens: 700
    )

    public static let qwen3Medium = DigestModel(
        repository: "Qwen/Qwen3-4B-GGUF",
        revision: "bc640142c66e1fdd12af0bd68f40445458f3869b",
        file: EmbeddingModel.File(
            path: "Qwen3-4B-Q4_K_M.gguf",
            sha256: "7485fe6f11af29433bc51cab58009521f205840f5b4ae3a32fa7f92e8534fdf5",
            bytes: 2_497_280_256
        ),
        contextTokens: 12_288,
        chunkTokens: 8_000,
        maxInputTokens: 64_000,
        answerTokens: 900
    )
}
