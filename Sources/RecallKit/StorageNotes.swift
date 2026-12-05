import Foundation
import RecallStorage

public enum StorageNotes {
    public static func lines(in dataDirectory: URL, purgePending: Bool) -> [String] {
        var lines: [String] = []
        if purgePending {
            lines.append(
                "Scrub pending: deleted text is out of search, but scrubbing it from the database "
                    + "file did not finish. Recall finishes it at its next start, delete or "
                    + "retention run."
            )
        }
        let waiting = PendingMediaRows.count(in: MediaFolder(dataDirectory: dataDirectory))
        if waiting > 0 {
            lines.append(
                "Media waiting: \(recordings(waiting)) saved to disk but not yet in the database. "
                    + "Recall adds them at its next start or retention run."
            )
        }
        let lost = MediaLossLog(dataDirectory: dataDirectory).entries()
        if let last = lost.max() {
            lines.append(
                "Media lost:    \(recordings(lost.count)) could not be added to the database "
                    + "and will be removed, the last on "
                    + "\(last.formatted(date: .abbreviated, time: .shortened))."
            )
        }
        return lines
    }

    private static func recordings(_ count: Int) -> String {
        count == 1 ? "1 recording" : "\(count) recordings"
    }
}
