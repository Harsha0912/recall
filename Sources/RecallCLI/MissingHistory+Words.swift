import Foundation
import RecallKit

extension MissingHistory {
    static func line(in directory: URL) -> String { Self(in: directory).line }

    var line: String {
        switch self {
        case .nothingRecorded: "No recordings yet."
        case .onlyCopiesLeft: "The main database is missing. Local backup files remain."
        case .unclear: "No Recall database found."
        }
    }

    var moments: String { self == .nothingRecorded ? "none" : "unknown" }

    var advice: String {
        let copy =
            "copy the whole folder before you open Recall, because Recall can start an empty "
            + "database there."
        return switch self {
        case .nothingRecorded: "Start Recall.app, or run `recall capture --once`, first."
        case .onlyCopiesLeft: "First, " + copy
        case .unclear: "If Recall is restoring your history, let it finish first. If not, " + copy
        }
    }
}
