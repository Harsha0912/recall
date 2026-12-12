import CryptoKit
import Foundation

public struct ModelFolder: Sendable {
    public typealias Fetch = @Sendable (URL) async throws -> URL

    public let root: URL
    private let fetch: Fetch

    public init(root: URL, fetch: @escaping Fetch = ModelFolder.fetchFromNetwork) {
        self.root = root
        self.fetch = fetch
    }

    public static func standard(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ModelFolder {
        if let path = environment["RECALL_MODELS_DIR"], !path.isEmpty {
            return ModelFolder(root: URL(fileURLWithPath: path))
        }
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )
        return ModelFolder(root: support[0].appendingPathComponent("Recall/models"))
    }

    public func url(for model: EmbeddingModel) -> URL {
        url(repository: model.repository, revision: model.revision)
    }

    public func url(repository: String, revision: String) -> URL {
        root.appendingPathComponent(repository).appendingPathComponent(revision)
    }

    public func isDownloaded(_ model: EmbeddingModel) -> Bool {
        isDownloaded(repository: model.repository, revision: model.revision)
    }

    public func isDownloaded(repository: String, revision: String) -> Bool {
        FileManager.default.fileExists(atPath: url(repository: repository, revision: revision).path)
    }

    @discardableResult
    public func download(_ model: EmbeddingModel) async throws -> URL {
        try await download(
            repository: model.repository,
            revision: model.revision,
            files: model.files
        )
    }

    @discardableResult
    public func download(
        repository: String,
        revision: String,
        files: [EmbeddingModel.File]
    ) async throws -> URL {
        let finalURL = url(repository: repository, revision: revision)
        if isDownloaded(repository: repository, revision: revision) {
            return finalURL
        }
        let fileManager = FileManager.default
        let partial = finalURL.deletingLastPathComponent()
            .appendingPathComponent(".\(revision).\(UUID().uuidString).partial")
        try fileManager.createDirectory(at: partial, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: partial) }
        for file in files {
            let address = try Self.remoteURL(of: file, repository: repository, revision: revision)
            let downloaded = try await fetch(address)
            try Self.check(downloaded, against: file)
            let target = partial.appendingPathComponent(file.path)
            try fileManager.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fileManager.moveItem(at: downloaded, to: target)
        }
        do {
            try fileManager.moveItem(at: partial, to: finalURL)
        } catch  where isDownloaded(repository: repository, revision: revision) {
        }
        return finalURL
    }

    static func remoteURL(of file: EmbeddingModel.File, in model: EmbeddingModel) throws -> URL {
        try remoteURL(of: file, repository: model.repository, revision: model.revision)
    }

    static func remoteURL(
        of file: EmbeddingModel.File,
        repository: String,
        revision: String
    ) throws -> URL {
        let address = "https://huggingface.co/\(repository)/resolve/\(revision)/\(file.path)"
        guard let url = URL(string: address) else {
            throw ModelDownloadError.badAddress(address)
        }
        return url
    }

    static func check(_ downloaded: URL, against file: EmbeddingModel.File) throws {
        let data = try Data(contentsOf: downloaded, options: .alwaysMapped)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == file.sha256 else {
            try? FileManager.default.removeItem(at: downloaded)
            throw ModelDownloadError.checksumMismatch(file: file.path)
        }
    }

    public static let fetchFromNetwork: Fetch = { url in
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (temporaryURL, response) = try await session.download(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw ModelDownloadError.httpStatus(status, url: url.absoluteString)
        }
        return temporaryURL
    }
}

public enum ModelDownloadError: Error, Equatable, CustomStringConvertible {
    case httpStatus(Int, url: String)
    case checksumMismatch(file: String)
    case badAddress(String)

    public var description: String {
        switch self {
        case .httpStatus(let status, let url): "Download failed with HTTP \(status): \(url)"
        case .checksumMismatch(let file): "Downloaded \(file) does not match its checksum."
        case .badAddress(let address): "Not a valid download address: \(address)"
        }
    }
}
