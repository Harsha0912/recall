import Foundation
import RecallCore

/// Everything a recorder needs to save what it captures. The app builds one
/// at launch and hands the same one to every `CaptureSource`.
///
/// Recorders take this in their `init(context:)`, so adding something a
/// recorder needs means adding a field here, not changing the app's list.
public struct CaptureContext: Sendable {
    /// Settings from `config.json`, plus the data folder.
    public var config: RecallConfig
    /// The Mac's own tier. `config.transcriptionTier` can override it.
    public var hardware: HardwareTier
    /// The open database, shared by every recorder.
    public var database: RecallDatabase
    /// Where encrypted audio and video files go. The media key is read (or
    /// made) the first time a recorder asks for the store, not at launch.
    public var mediaFiles: LazyMediaFiles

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
    }

    public var dataDirectory: URL { config.dataDirectory }

    /// The tier everything runs at, after the user's setting.
    public var tier: HardwareTier { config.transcriptionTier.resolved(for: hardware) }

    public var retention: RetentionPolicy {
        RetentionPolicy.resolve(config: config, hardware: hardware)
    }

    public var visualRecord: VisualRecordPolicy {
        VisualRecordPolicy.resolve(config: config, hardware: hardware)
    }
}

/// Opens the `EncryptedFileStore` the first time someone needs it.
///
/// Opening reads the media key from the Keychain and makes it on first use.
/// Doing that lazily means a launch that records no audio or video never
/// touches that Keychain item.
public final class LazyMediaFiles: @unchecked Sendable {
    private let open: @Sendable () throws -> EncryptedFileStore
    private var opened: EncryptedFileStore?
    private let lock = NSLock()

    public init(open: @escaping @Sendable () throws -> EncryptedFileStore) {
        self.open = open
    }

    /// The store for `dataDirectory` with the key from `keyStore`.
    public convenience init(dataDirectory: URL, keyStore: KeyStore & Sendable) {
        self.init { try EncryptedFileStore.open(in: dataDirectory, keyStore: keyStore) }
    }

    /// The store, opened on the first call. A failed open is tried again on
    /// the next call.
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
