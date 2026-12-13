import Foundation
import RecallEmbeddings
import RecallStorage

public struct DigestModel: Equatable, Sendable {
    public var repository: String
    public var revision: String
    public var file: EmbeddingModel.File
    public var contextTokens: Int

    public var downloadBytes: Int { file.bytes }

    public var gigabytes: String { String(format: "%.1f GB", Double(file.bytes) / 1e9) }

    public func fileURL(in folder: ModelFolder) -> URL {
        folder.url(repository: repository, revision: revision).appendingPathComponent(file.path)
    }

    public func isDownloaded(in folder: ModelFolder) -> Bool {
        folder.isDownloaded(repository: repository, revision: revision)
    }

    @discardableResult
    public func download(into folder: ModelFolder) async throws -> URL {
        guard let lock = try ProcessLock.digestDownload.tryAcquire(in: folder.root) else {
            throw DigestFailure.downloadBusy
        }
        defer { lock.release() }
        if isDownloaded(in: folder) { return fileURL(in: folder) }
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
        contextTokens: 8_192
    )
}
