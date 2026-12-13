import Foundation
import RecallStorage

public actor OffloadedMedia {
    private let mediaFolder: MediaFolder
    private let restore: @Sendable (String) async throws -> Void
    private var running: [String: Task<Void, any Error>] = [:]

    public init(
        mediaFolder: MediaFolder,
        restore: @escaping @Sendable (String) async throws -> Void
    ) {
        self.mediaFolder = mediaFolder
        self.restore = restore
    }

    public func ensure(_ file: String, stillListed: @Sendable () throws -> Bool) async throws {
        let url = try mediaFolder.url(for: file)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let restore = self.restore
        let task = running[file] ?? Task { try await restore(file) }
        running[file] = task
        let result = await task.result
        if running[file] == task { running[file] = nil }
        try result.get()
        guard try stillListed() else {
            try? mediaFolder.delete(file)
            throw CocoaError(.fileNoSuchFile)
        }
    }
}
