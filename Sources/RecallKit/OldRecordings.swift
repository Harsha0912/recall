import Foundation

public struct OldRecordings: Equatable, Sendable {
    public var videos = 0
    public var sounds = 0
    public var texts = 0
    public var pins = 0
    public var olderText = false

    public init(videos: Int = 0, sounds: Int = 0, texts: Int = 0, pins: Int = 0) {
        self.videos = videos
        self.sounds = sounds
        self.texts = texts
        self.pins = pins
    }

    public func list(locale: Locale = .current) -> String? {
        var parts = [
            (videos, "video", "videos"), (sounds, "sound recording", "sound recordings"),
            (texts, "text", "texts"), (pins, "pin", "pins"),
        ].filter { $0.0 > 0 }.map { count, one, many in
            "\(count.formatted(.number.locale(locale))) \(count == 1 ? one : many)"
        }
        if olderText { parts.append("the oldest text") }
        guard let last = parts.popLast() else { return nil }
        return parts.isEmpty ? last : parts.joined(separator: ", ") + " and " + last
    }
}
