import Foundation

extension RecallDatabase {
    public static let fileName = "recall.db"

    public static func open(
        in directory: URL,
        keyStore: KeyStore,
        upgrade: DatabaseUpgrade = DatabaseUpgrade()
    ) throws -> RecallDatabase {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        let databaseURL = directory.appendingPathComponent(fileName)
        if !fileManager.fileExists(atPath: databaseURL.path) {
            fileManager.createFile(
                atPath: databaseURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            )
        }
        let database = try RecallDatabase(
            databaseURL: databaseURL,
            keyStore: keyStore,
            upgrade: upgrade
        )
        for suffix in ["", "-wal", "-shm"] {
            let path = databaseURL.path + suffix
            if fileManager.fileExists(atPath: path) {
                try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            }
        }
        return database
    }

    public static func openExisting(
        in directory: URL,
        keyStore: KeyStore,
        upgrade: DatabaseUpgrade = DatabaseUpgrade()
    ) throws -> RecallDatabase? {
        let databaseURL = directory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            return nil
        }
        return try open(in: directory, keyStore: keyStore, upgrade: upgrade)
    }
}
