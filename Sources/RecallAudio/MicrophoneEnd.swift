import Foundation
import RecallStorage

package enum MicrophoneEnd {
    enum Clip {
        case open, closed, failed
    }

    static let longestClip: TimeInterval = 40
    static let patience: TimeInterval = 600
    static let quietChecks = 3

    static func settles(
        after end: Date,
        clip: () async -> Clip,
        written: () throws -> Bool,
        now: () -> Date,
        tick: () async throws -> Void
    ) async -> Bool {
        var quiet = 0
        while now().timeIntervalSince(end) < patience {
            do {
                try await tick()
                switch await clip() {
                case .failed: return false
                case .open: quiet = 0
                case .closed: quiet += 1
                }
                let closed =
                    quiet >= quietChecks || now().timeIntervalSince(end) >= longestClip
                if closed, try written() { return true }
            } catch {
                return false
            }
        }
        return false
    }

    static func isWritten(in database: RecallDatabase, until end: Date) throws -> Bool {
        try database.audioSegments
            .segments(from: end.addingTimeInterval(-longestClip), to: end)
            .filter { $0.stream == .mic }
            .allSatisfy { clip in
                guard let id = clip.id else { return false }
                return try database.transcripts.hasTranscript(
                    audioSegmentID: id,
                    from: clip.startedAt,
                    to: clip.endedAt
                )
            }
    }
}

extension AudioRecorder {
    package nonisolated func writesMicrophone(
        until end: Date,
        in database: RecallDatabase,
        now: () -> Date = Date.init,
        tick: () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }
    ) async -> Bool {
        await MicrophoneEnd.settles(
            after: end,
            clip: {
                let holding = await isHoldingAudio()
                guard await !statusLine().contains("last save failed") else { return .failed }
                return holding ? .open : .closed
            },
            written: { try MicrophoneEnd.isWritten(in: database, until: end) },
            now: now,
            tick: tick
        )
    }
}
