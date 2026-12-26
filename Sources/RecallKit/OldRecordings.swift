import Foundation

public struct OldRecordings: Equatable, Sendable {
    public var videos = 0
    public var sounds = 0
    public var texts = 0
    public var pins = 0
    public var databaseCopies = 0
    public var earlier = 0
    public var olderText = false
    public var onlyInBackup = 0

    public init(
        videos: Int = 0,
        sounds: Int = 0,
        texts: Int = 0,
        pins: Int = 0,
        databaseCopies: Int = 0,
        earlier: Int = 0
    ) {
        self.videos = videos
        self.sounds = sounds
        self.texts = texts
        self.pins = pins
        self.databaseCopies = databaseCopies
        self.earlier = earlier
    }

    public func sentence(movesToDrive: Bool, locale: Locale = .current) -> String {
        func counted(_ count: Int, _ one: String, _ many: String) -> String? {
            count == 0
                ? nil : "\(count.formatted(.number.locale(locale))) \(count == 1 ? one : many)"
        }
        let mediaParts: [String?] = [
            counted(videos, "video", "videos"),
            counted(sounds, "sound recording", "sound recordings"),
        ]
        let otherParts: [String?] = [
            counted(texts, "text", "texts"), counted(pins, "pin", "pins"),
            olderText ? "the oldest text and its pins" : nil,
            counted(databaseCopies, "old database copy", "old database copies"),
            counted(
                movesToDrive ? 0 : earlier,
                "recording from an earlier history",
                "recordings from an earlier history"
            ),
        ]
        let media: [String] = mediaParts.compactMap { $0 }
        let others: [String] = otherParts.compactMap { $0 }
        let moved: [String] = movesToDrive ? media : []
        let deleted: [String] = movesToDrive ? others : media + others
        if moved.isEmpty, deleted.isEmpty { return "there’s nothing to clean up yet" }
        if moved.isEmpty {
            return "Recall can delete what’s past your limits: \(Self.joined(deleted))"
        }
        let rest = deleted.isEmpty ? "" : ", and delete \(Self.joined(deleted))"
        return "Recall can move what’s past your limits to Google Drive: "
            + "\(Self.joined(moved))\(rest)"
    }

    private static func joined(_ parts: [String]) -> String {
        guard let last = parts.last, parts.count > 1 else { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " and " + last
    }
}
