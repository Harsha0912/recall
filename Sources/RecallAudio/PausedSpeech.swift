import Foundation
import RecallStorage

public struct PausedSpeech: Equatable, Sendable {
    public static let length: TimeInterval = 60

    public let start: Date
    public let end: Date
    let saved: [AudioSegment]
    let misdated: [AudioSegment]

    public init(pausedAt: Date) {
        self.init(pausedAt: pausedAt, saved: [], misdated: [])
    }

    init(pausedAt: Date, saved: [AudioSegment], misdated: [AudioSegment]) {
        start = pausedAt.addingTimeInterval(-Self.length)
        end = pausedAt
        self.saved = saved
        self.misdated = misdated
    }

    public func includes(_ clip: AudioSegment) -> Bool {
        isMisdated(clip) || clip.startedAt < end && clip.endedAt > start
    }

    func crosses(_ clip: AudioSegment) -> Bool {
        !isMisdated(clip) && clip.startedAt < start && clip.endedAt > start
    }

    private func isMisdated(_ clip: AudioSegment) -> Bool {
        misdated.contains { $0.file == clip.file }
    }
}
