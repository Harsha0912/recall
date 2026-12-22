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
            connect: { DriveClient(accessToken: await session.pinnedToken()) }
        )
    }

    public static func owns(_ driveFile: String) -> Bool {
        driveFile.hasPrefix(DriveBackupStore.prefix)
    }
}

extension FullRestore {
    public static func live(dataDirectory: URL, session: DriveSession) -> FullRestore {
        FullRestore(
            dataDirectory: dataDirectory,
            keyStore: KeychainKeyStore(),
            connect: { DriveClient(accessToken: await session.pinnedToken()) }
        )
    }

    public static func isFreshMac(
        dataDirectory: URL,
        keyStore: any KeyStore = KeychainKeyStore(allowsInteraction: false)
    ) -> Bool {
        let database = dataDirectory.appendingPathComponent(RecallDatabase.fileName)
        guard !FileManager.default.fileExists(atPath: database.path) else { return false }
        do {
            return try keyStore.readKey(named: .database) == nil
                && keyStore.readKey(named: .media) == nil
        } catch {
            return false
        }
    }
}
