import Foundation

public enum GoogleDriveSwitch {
    static let fileName = "google-drive-on"

    public static let cleanupNote =
        "Keeping old video and audio on Google Drive has ended, but it's still on here. Recall "
        + "deletes nothing by age or space until you turn it off in Settings → Storage. Use "
        + "--dry-run to see what it would delete after that."

    public static func isOn(in dataDirectory: URL) -> Bool {
        FileManager.default.fileExists(atPath: url(in: dataDirectory).path)
    }

    public static func set(_ isOn: Bool, in dataDirectory: URL) throws {
        let file = url(in: dataDirectory)
        if isOn {
            try FileManager.default.createDirectory(
                at: dataDirectory,
                withIntermediateDirectories: true
            )
            try Data().write(to: file, options: .atomic)
        } else if Self.isOn(in: dataDirectory) {
            try FileManager.default.removeItem(at: file)
        }
    }

    static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(fileName)
    }
}
