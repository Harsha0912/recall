import Foundation
import RecallCore
import RecallStorage

struct RestoredBackup: Codable, Equatable {
    static let fileName = RecallConfig.restoredFileName

    var account: String
    var backup: UUID
    var restoredAt: Date?

    func isFrom(_ account: String, _ backup: UUID) -> Bool {
        self.account == account && self.backup == backup
    }

    static func mayHoldRecordings(of dataDirectory: URL) -> Bool {
        [fileName, FullBackupState.fileName].contains {
            FileManager.default.fileExists(atPath: dataDirectory.appendingPathComponent($0).path)
        }
    }

    static func keptForSpace(in dataDirectory: URL) -> Date {
        let file = dataDirectory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: file.path) else { return .distantPast }
        return load(in: dataDirectory)?.restoredAt ?? .distantFuture
    }

    static func neverSent(in database: RecallDatabase) throws -> Set<String> {
        try database.video.filesWithoutFrames()
            .filter { CoverageFiles.localPath(forWitness: $0) != nil }
    }

    static func load(in dataDirectory: URL) -> RestoredBackup? {
        let file = dataDirectory.appendingPathComponent(fileName)
        return (try? Data(contentsOf: file)).flatMap {
            try? JSONDecoder().decode(Self.self, from: $0)
        }
    }

    func save(in dataDirectory: URL) throws {
        let file = dataDirectory.appendingPathComponent(Self.fileName)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: file.path
        )
        try DurableFile.sync(file)
    }
}
