import Foundation

public enum DriveCopiesLeft {
    static let fileName = "google-drive-kept"

    package static let howToDelete =
        "To delete them yourself, open Google Drive in a browser with the Google account you used. "
        + "Choose Settings, then Manage apps. Find Recall there, or your own Google project if you "
        + "built Recall with one. Choose Options, then Delete hidden app data. That "
        + "deletes all of Recall’s video and audio in that account, also from another Mac, "
        + "and full backups."

    package static let deleteNote =
        "Google Drive may still have copies of video and audio from this time, made by the older "
        + "setting that kept old recordings there. Recall can’t delete them. " + howToDelete

    static let cleanupNote =
        "Copies of older ones may still be on Google Drive. `recall status` says how to delete them."

    public static func note(in directory: URL) -> String? {
        guard !GoogleDriveSwitch.isOn(in: directory), until(in: directory) != nil else {
            return nil
        }
        return "Google Drive may still have copies of older video and audio, made by the older "
            + "setting that kept old recordings there. They stay when a recording is deleted here, "
            + "by you or by a limit. " + howToDelete
    }

    static func mayHold(_ started: [Date], in directory: URL) -> Bool {
        guard let oldest = started.min(), let until = until(in: directory) else { return false }
        return oldest < until && !GoogleDriveSwitch.isOn(in: directory)
    }

    static func mark(
        in directory: URL,
        name: String = fileName,
        at now: Date = Date()
    ) throws {
        let last = until(in: directory, name: name).map { max($0, now) } ?? now
        try Data("\(last.timeIntervalSince1970)\n".utf8)
            .write(to: directory.appendingPathComponent(name), options: .atomic)
    }

    static func until(in directory: URL, name: String = fileName) -> Date? {
        let file = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        guard let seconds = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
            seconds.isFinite
        else { return .distantFuture }
        return Date(timeIntervalSince1970: seconds)
    }
}
