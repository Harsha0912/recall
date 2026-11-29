import CryptoKit
import Foundation

/// Where embedding models are kept, and how they get there.
///
/// Models live in `~/Library/Application Support/Recall/models`, outside the
/// data folder: they hold nothing private, every data folder can share them,
/// and deleting your history should not mean downloading them again.
/// `RECALL_MODELS_DIR` points somewhere else, for tests.
///
/// A model is downloaded into a hidden `.partial` folder, every file is
/// checked against its SHA-256, and only then is the folder renamed into
/// place. So a model folder that exists is always complete.
public struct ModelFolder: Sendable {
    /// Fetches one URL to a temporary file. Tests pass a fake, so they never
    /// touch the network.
    public typealias Fetch = @Sendable (URL) async throws -> URL

    public let root: URL
    private let fetch: Fetch

    public init(root: URL, fetch: @escaping Fetch = ModelFolder.fetchFromNetwork) {
        self.root = root
        self.fetch = fetch
    }

    /// The folder the app and the CLI use.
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

    /// The folder that holds one model's files once it is downloaded.
    public func url(for model: EmbeddingModel) -> URL {
        root.appendingPathComponent(model.repository).appendingPathComponent(model.revision)
    }

    public func isDownloaded(_ model: EmbeddingModel) -> Bool {
        FileManager.default.fileExists(atPath: url(for: model).path)
    }

    /// Downloads `model` unless it is already here, and returns its folder.
    ///
    /// Files come straight from huggingface.co at the pinned commit. No
    /// account, no token and no cookie is sent.
    @discardableResult
    public func download(_ model: EmbeddingModel) async throws -> URL {
        let finalURL = url(for: model)
        if isDownloaded(model) {
            return finalURL
        }
        let fileManager = FileManager.default
        // Each download gets its own hidden folder, so the app and
        // `recall index run` can download at the same time without
        // writing into each other's files. It is removed however we leave.
        let partial = finalURL.deletingLastPathComponent()
            .appendingPathComponent(".\(model.revision).\(UUID().uuidString).partial")
        try fileManager.createDirectory(at: partial, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: partial) }
        for file in model.files {
            let downloaded = try await fetch(try Self.remoteURL(of: file, in: model))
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
        } catch  where isDownloaded(model) {
            // Another download finished first. Its copy is just as good.
        }
        return finalURL
    }

    static func remoteURL(of file: EmbeddingModel.File, in model: EmbeddingModel) throws -> URL {
        let address =
            "https://huggingface.co/\(model.repository)/resolve/\(model.revision)/\(file.path)"
        guard let url = URL(string: address) else {
            throw ModelDownloadError.badAddress(address)
        }
        return url
    }

    /// Throws `ModelDownloadError.checksumMismatch` unless the file hashes
    /// to the pinned value. The file is deleted when it does not.
    static func check(_ downloaded: URL, against file: EmbeddingModel.File) throws {
        let data = try Data(contentsOf: downloaded, options: .alwaysMapped)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == file.sha256 else {
            try? FileManager.default.removeItem(at: downloaded)
            throw ModelDownloadError.checksumMismatch(file: file.path)
        }
    }

    /// The real fetch: one plain HTTPS GET with an ephemeral session, so no
    /// cookies or cached credentials go along.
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

/// Why a model could not be downloaded.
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
