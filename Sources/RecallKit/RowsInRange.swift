import Foundation
import RecallStorage

public struct RowsInRange: Equatable, Sendable {
    public static let audioStopAllowance: TimeInterval = 5

    public var moments: Int
    public var frames: Int
    public var audioSegments: Int

    public init(moments: Int, frames: Int, audioSegments: Int) {
        self.moments = moments
        self.frames = frames
        self.audioSegments = audioSegments
    }

    public var total: Int { moments + frames + audioSegments }

    public var line: String {
        "moments \(moments), frames \(frames), audio clips \(audioSegments)"
    }

    public static func count(in database: RecallDatabase, from: Date, to: Date) throws
        -> RowsInRange
    {
        let inside = { (date: Date) in date >= from && date < to }
        let moments = try database.moments.moments(from: from, to: to).filter {
            inside($0.timestamp) || $0.updatedAt.map(inside) == true
        }
        let frames = try database.video.frames(from: from, to: to).filter { inside($0.capturedAt) }
        let audioCutoff = from.addingTimeInterval(audioStopAllowance)
        let audio = try database.audioSegments.segments(from: from, to: to).filter {
            inside($0.startedAt) || $0.endedAt > audioCutoff
        }
        return RowsInRange(moments: moments.count, frames: frames.count, audioSegments: audio.count)
    }
}
