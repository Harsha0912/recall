import Foundation
import RecallCore

public struct CaptureContext: Sendable {
    public var config: RecallConfig
    public var hardware: HardwareTier
    public var database: RecallDatabase
    public var mediaFiles: LazyMediaFiles
    public let exclusions: LiveExclusions

    public init(
        config: RecallConfig,
        hardware: HardwareTier,
        database: RecallDatabase,
        mediaFiles: LazyMediaFiles
    ) {
        self.config = config
        self.hardware = hardware
        self.database = database
        self.mediaFiles = mediaFiles
        exclusions = LiveExclusions(config.exclusions)
    }

    public var dataDirectory: URL { config.dataDirectory }

    public var tier: HardwareTier { config.transcriptionTier.resolved(for: hardware) }

    public var retention: RetentionPolicy {
        RetentionPolicy.resolve(config: config, hardware: hardware)
    }

    public var visualRecord: VisualRecordPolicy {
        VisualRecordPolicy.resolve(config: config, hardware: hardware)
    }
}

public final class LazyMediaFiles: @unchecked Sendable {
    private let open: @Sendable () throws -> EncryptedFileStore
    private var opened: EncryptedFileStore?
    private let lock = NSLock()

    public init(open: @escaping @Sendable () throws -> EncryptedFileStore) {
        self.open = open
    }

    public convenience init(dataDirectory: URL, keyStore: KeyStore & Sendable) {
        self.init { try EncryptedFileStore.open(in: dataDirectory, keyStore: keyStore) }
    }

    public func store() throws -> EncryptedFileStore {
        lock.lock()
        defer { lock.unlock() }
        if let opened {
            return opened
        }
        let store = try open()
        opened = store
        return store
    }
}
