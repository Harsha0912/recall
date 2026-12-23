import Foundation
import RecallDrive
import RecallKeychain
import RecallStorage

extension FullBackup {
    public static func live(
        database: RecallDatabase,
        dataDirectory: URL,
        session: DriveSession
    ) throws -> FullBackup {
        FullBackup(
            database: database,
            dataDirectory: dataDirectory,
            keys: try RecoveryKeys(from: KeychainKeyStore(allowsInteraction: false)),
            connect: { await session.pinnedClient() }
        )
    }

    public static func owns(_ driveFile: String) -> Bool {
        driveFile.hasPrefix(DriveBackupStore.prefix) || driveFile.hasPrefix(RecordingName.root)
    }
}

public enum RestoreOffer: Equatable, Sendable {
    case none, restore, unlock
}

extension FullRestore {
    public static func live(dataDirectory: URL, session: DriveSession) -> FullRestore {
        FullRestore(
            dataDirectory: dataDirectory,
            keyStore: KeychainKeyStore(),
            connect: { await session.pinnedClient() }
        )
    }

    public static func isFreshMac(
        dataDirectory: URL,
        keyStore: any KeyStore = KeychainKeyStore(allowsInteraction: false)
    ) -> Bool {
        let database = dataDirectory.appendingPathComponent(RecallDatabase.fileName)
        guard !FileManager.default.fileExists(atPath: database.path),
            !MediaFolder(dataDirectory: dataDirectory).hasFiles()
        else { return false }
        do {
            guard try !DatabaseUpgrade.hasBackupFiles(in: dataDirectory) else { return false }
            return try keyStore.readKey(named: .database) == nil
                && keyStore.readKey(named: .media) == nil
        } catch {
            return false
        }
    }

    public static func offer(
        dataDirectory: URL,
        keyStore: any KeyStore = KeychainKeyStore(allowsInteraction: false)
    ) -> RestoreOffer {
        if isFreshMac(dataDirectory: dataDirectory, keyStore: keyStore) { return .restore }
        let database = dataDirectory.appendingPathComponent(RecallDatabase.fileName)
        let found = try? FileManager.default.attributesOfItem(atPath: database.path)
        guard let size = found?[.size] as? NSNumber, size.int64Value > 0 else { return .none }
        do {
            return try keyStore.readKey(named: .database) == nil ? .unlock : .none
        } catch {
            return .none
        }
    }
}
