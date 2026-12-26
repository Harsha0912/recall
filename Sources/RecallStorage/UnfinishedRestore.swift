import Foundation

package struct UnfinishedRestore: Codable {
    package static let fileName = "restore-unfinished.json"

    var databaseChangedAt: Date
    var restored: RestoredHistory

    static func save(_ restored: RestoredHistory, of database: URL, in directory: URL) throws {
        guard let changedAt = changeDate(of: database) else {
            throw CocoaError(.fileReadUnknown)
        }
        let file = directory.appendingPathComponent(fileName)
        try JSONEncoder().encode(Self(databaseChangedAt: changedAt, restored: restored))
            .write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try DurableFile.sync(file)
    }

    static func load(for database: URL, in directory: URL) -> RestoredHistory? {
        let file = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: file),
            let saved = try? JSONDecoder().decode(Self.self, from: data),
            saved.databaseChangedAt == changeDate(of: database)
        else { return nil }
        return saved.restored
    }

    static func clear(in directory: URL) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(fileName))
    }

    private static func changeDate(of file: URL) -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        return attributes?[.modificationDate] as? Date
    }
}
