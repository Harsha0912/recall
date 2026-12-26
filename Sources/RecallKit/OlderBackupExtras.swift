import Foundation
import RecallStorage

public struct OlderBackupExtras: Equatable, Sendable {
    package var others = OtherBackups()
    package var recordings: [String: String] = [:]
    package var sentAgain: [String: String] = [:]
    package var removed = 0
    package var hasRemovedTheRest = false

    public init() {}

    package init(
        others: OtherBackups = OtherBackups(),
        recordings: [String: String] = [:],
        sentAgain: [String: String] = [:],
        removed: Int = 0
    ) {
        self.others = others
        self.recordings = recordings
        self.sentAgain = sentAgain
        self.removed = removed
    }

    func covers(_ found: OlderBackupExtras) -> Bool {
        others.covers(found.others)
            && found.recordings.allSatisfy { recordings[$0.key] == $0.value }
    }

    var question: String {
        [gone, unknownRecordings, knownRecordings, newerBackup, unfinishedBackup, loss]
            .compactMap { $0 }.joined(separator: " ")
    }

    private var gone: String? {
        if hasRemovedTheRest {
            return "Recall already removed the older backup, but then something new came in."
        }
        guard removed > 0 else { return nil }
        return "Recall already removed \(Self.recordings(removed)) from the older backup, but not "
            + "its text and database. Then something new came in."
    }

    private var unknownRecordings: String? {
        switch recordings.count {
        case 0: nil
        case 1:
            "The older backup has 1 recording that isn't in this history. It was recorded "
                + "elsewhere since, or deleted here."
        case let count:
            "The older backup has \(count) recordings that aren't in this history. They were "
                + "recorded elsewhere since, or deleted here."
        }
    }

    private var knownRecordings: String? {
        guard !sentAgain.isEmpty else { return nil }
        let isOne = sentAgain.count == 1
        return "\(Self.recordings(sentAgain.count)) \(isOne ? "was" : "were") sent to it again. "
            + "This history has \(isOne ? "it" : "them") too, but another Mac may still be using "
            + "the older backup."
    }

    private var newerBackup: String? {
        guard !others.finished.isEmpty else { return nil }
        return "The older backup was updated after this history was copied from it, so it can hold "
            + "things that aren't on this Mac."
    }

    private var unfinishedBackup: String? {
        guard !others.unfinished.isEmpty else { return nil }
        return "The older backup also has parts of a backup that isn't complete. Another Mac may "
            + "still be sending it, or an earlier removal didn't finish."
    }

    private var loss: String {
        guard !recordings.isEmpty || !others.finished.isEmpty else {
            return "Removing the older backup deletes that from Google Drive too."
        }
        guard others.finished.isEmpty, recordings.count == 1 else {
            return "These may be the only copies. Removing the older backup deletes them from "
                + "Google Drive."
        }
        return "This may be the only copy. Removing the older backup deletes it from Google Drive."
    }

    private static func recordings(_ count: Int) -> String {
        "\(count) \(count == 1 ? "recording" : "recordings")"
    }
}
