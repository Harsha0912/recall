import Foundation
import RecallStorage

package enum BackupLeft {
    static let fileName = "full-backup-left"

    package static let note =
        "An earlier full backup may still be on Google Drive, maybe in another Google account. It "
        + "can hold what you’ve deleted since, and Recall can’t remove it."
    static let deleteNote =
        "An earlier full backup may still be on Google Drive and hold what you deleted. Recall "
        + "can’t remove it. Settings → Storage says how."
    static let sourceNoteWhileOff =
        "The backup this history came from can still hold what you deleted. Recall removes nothing "
        + "there while Back Up Everything is off."
    static let sourceNote =
        "The older backup this history came from can still hold what you deleted, until you remove "
        + "it in Settings → Storage."

    package static func isKnown(in directory: URL) -> Bool {
        DriveCopiesLeft.until(in: directory, name: fileName) != nil
    }

    static func mark(in directory: URL, at now: Date = Date()) throws {
        try DriveCopiesLeft.mark(in: directory, name: fileName, at: now)
    }

    static func note(
        deletingFrom start: Date,
        in directory: URL,
        database: RecallDatabase
    ) -> String? {
        var notes: [String] = []
        if let backup = try? database.restoredBackup() {
            let source = RestoredBackup.load(in: directory)
            let restoredAt = source?.backup == backup ? source?.restoredAt : nil
            if start < restoredAt ?? .distantFuture {
                notes.append(
                    FullBackupState.exists(in: directory) ? sourceNote : sourceNoteWhileOff
                )
            }
        }
        let isLeaving = (try? FullBackupState.load(in: directory))?.leavesCopy == true
        let until = DriveCopiesLeft.until(in: directory, name: fileName)
        if isLeaving || start < until ?? .distantPast { notes.append(deleteNote) }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }
}

extension FullBackup {
    package static func hasEarlierCode(for database: RecallDatabase, in directory: URL) -> Bool {
        do {
            return try database.restoredBackup() != nil || BackupLeft.isKnown(in: directory)
        } catch {
            return true
        }
    }
}
