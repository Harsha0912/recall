import Foundation
import RecallStorage

enum MissingDatabase {
    case nothingRecorded, onlyCopiesLeft, unreadable

    init(in directory: URL) {
        do {
            self =
                try DatabaseUpgrade.hasBackupFiles(in: directory)
                ? .onlyCopiesLeft : .nothingRecorded
        } catch {
            self = .unreadable
        }
    }

    static func line(in directory: URL) -> String { Self(in: directory).line }

    var line: String {
        switch self {
        case .nothingRecorded: "No recordings yet."
        case .onlyCopiesLeft: "The main database is missing. Local backup files remain."
        case .unreadable: "No Recall database found."
        }
    }

    var moments: String { self == .nothingRecorded ? "none" : "unknown" }

    var advice: String {
        self == .nothingRecorded
            ? "Start Recall.app, or run `recall capture --once`, first."
            : "Copy the whole folder before you open Recall, because Recall can start an empty "
                + "database there."
    }
}
