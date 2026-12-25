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

    public func sentence(locale: Locale = .current) -> String {
        func counted(_ count: Int, _ one: String, _ many: String) -> String? {
            count == 0
                ? nil : "\(count.formatted(.number.locale(locale))) \(count == 1 ? one : many)"
        }
        let counts: [String?] = [
            counted(videos, "video", "videos"),
            counted(sounds, "sound recording", "sound recordings"),
            counted(texts, "text", "texts"), counted(pins, "pin", "pins"),
            olderText ? "the oldest text and its pins" : nil,
            counted(databaseCopies, "old database copy", "old database copies"),
            counted(
                earlier,
                "recording from an earlier history",
                "recordings from an earlier history"
            ),
        ]
        let deleted: [String] = counts.compactMap { $0 }
        if deleted.isEmpty { return "there’s nothing to clean up yet" }
        return "Recall can delete what’s past your limits: \(Self.joined(deleted))"
    }

    private static func joined(_ parts: [String]) -> String {
        guard let last = parts.last, parts.count > 1 else { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " and " + last
    }
}
