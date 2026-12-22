import Foundation
import RecallStorage

public enum GoogleDriveSwitch {
    static let fileName = "google-drive-on"
    static let arrivingName = "google-drive-on-after-restore"

    public static let cleanupNote =
        "Google Drive is on, so the Recall app does this cleanup: it deletes old video and audio "
        + "only after checking the copies on Drive. Use --dry-run to see what it would delete."

    public static func isOn(in dataDirectory: URL) -> Bool {
        FileManager.default.fileExists(atPath: url(in: dataDirectory).path)
            || cameWithTheDatabase(in: dataDirectory)
    }

    public static func set(_ isOn: Bool, in dataDirectory: URL) throws {
        let file = url(in: dataDirectory)
        if isOn {
            try FileManager.default.createDirectory(
                at: dataDirectory,
                withIntermediateDirectories: true
            )
            try Data().write(to: file, options: .atomic)
        } else {
            for file in [file, arriving(in: dataDirectory)]
            where FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    public static func settle(in dataDirectory: URL) {
        guard cameWithTheDatabase(in: dataDirectory) else { return }
        guard (try? set(true, in: dataDirectory)) != nil else { return }
        try? FileManager.default.removeItem(at: arriving(in: dataDirectory))
    }

    static func turnOn(whenPlaced database: URL, in dataDirectory: URL) throws {
        let mark = arriving(in: dataDirectory)
        try Data(identity(of: database).utf8).write(to: mark, options: .atomic)
        try DurableFile.sync(mark)
    }

    private static func cameWithTheDatabase(in dataDirectory: URL) -> Bool {
        guard let mark = try? Data(contentsOf: arriving(in: dataDirectory)) else { return false }
        let database = dataDirectory.appendingPathComponent(RecallDatabase.fileName)
        return (try? identity(of: database)).map { Data($0.utf8) == mark } ?? false
    }

    private static func identity(of file: URL) throws -> String {
        let found = try FileManager.default.attributesOfItem(atPath: file.path)
        guard let number = found[.systemFileNumber] as? NSNumber,
            let made = found[.creationDate] as? Date
        else { throw CocoaError(.fileReadUnknown) }
        return "\(number) \(made.timeIntervalSince1970)"
    }

    private static func arriving(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(arrivingName)
    }

    static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(fileName)
    }
}
