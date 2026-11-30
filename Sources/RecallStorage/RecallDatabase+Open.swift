import Foundation

extension RecallDatabase {
    /// The database file name inside the data folder.
    public static let fileName = "recall.db"

    /// Opens the database inside `directory`, creating both on first use.
    ///
    /// The folder is made readable by this user only (0700), and so are the
    /// database and its `-wal` and `-shm` side files (0600). The database is
    /// encrypted anyway, but other accounts on the Mac have no reason to even
    /// list it. A folder that already exists is tightened too.
    public static func open(
        in directory: URL,
        keyStore: KeyStore = KeychainKeyStore()
    ) throws -> RecallDatabase {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        let databaseURL = directory.appendingPathComponent(fileName)
        // SQLite gives the -wal and -shm files the same permissions as the
        // main file, so making the main file 0600 first covers all three.
        if !fileManager.fileExists(atPath: databaseURL.path) {
            fileManager.createFile(
                atPath: databaseURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            )
        }
        let database = try RecallDatabase(databaseURL: databaseURL, keyStore: keyStore)
        for suffix in ["", "-wal", "-shm"] {
            let path = databaseURL.path + suffix
            if fileManager.fileExists(atPath: path) {
                try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            }
        }
        return database
    }

    /// Opens the database only if it already exists. Returns nil otherwise.
    ///
    /// `recall search` and `recall status` use this, so looking around on a
    /// Mac that never recorded creates no folder, no file and no Keychain key.
    public static func openExisting(
        in directory: URL,
        keyStore: KeyStore = KeychainKeyStore()
    ) throws -> RecallDatabase? {
        let databaseURL = directory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            return nil
        }
        return try open(in: directory, keyStore: keyStore)
    }
}
