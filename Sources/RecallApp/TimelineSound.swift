import AVFoundation
import RecallAudio
import RecallKit
import RecallStorage

@MainActor
protocol TimelineSound: AnyObject {
    var duration: TimeInterval { get }
    func play(from offset: TimeInterval) -> Bool
    func stop()
}

@MainActor
final class RecordedSound: TimelineSound {
    private let player: AVAudioPlayer

    init(clip: Data) throws {
        player = try AVAudioPlayer(data: clip)
        guard player.duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
    }

    var duration: TimeInterval { player.duration }

    func play(from offset: TimeInterval) -> Bool {
        player.pause()
        player.currentTime = min(max(offset, 0), player.duration)
        return player.play()
    }

    func stop() {
        player.pause()
    }
}

struct TimelineChanged: Error {}

struct TimelineClip: Sendable {
    let source: TimelineSource
    let data: Data?
    var isUnreached = false

    @concurrent
    static func load(
        _ speech: [TimelineSource: TimelineSpeech],
        items: [TimelineSource: SearchItem],
        context: CaptureContext,
        offloaded: OffloadedMedia?
    ) async throws -> [TimelineClip] {
        let database = context.database
        var files: [String: Data] = [:]
        var clips: [TimelineClip] = []
        for (source, item) in items.sorted(by: { $0.value.time < $1.value.time }) {
            try Task.checkCancellation()
            guard try TimelineEvidence.stored(item.source, database: database) == item.source
            else { throw TimelineChanged() }
            guard let wanted = speech[source] else { continue }
            let (data, isUnreached) = try await clip(
                wanted,
                files: &files,
                context: context,
                offloaded: offloaded
            )
            guard try TimelineEvidence.stored(item.source, database: database) == item.source
            else { throw TimelineChanged() }
            clips.append(TimelineClip(source: source, data: data, isUnreached: isUnreached))
        }
        return clips
    }

    private static func clip(
        _ wanted: TimelineSpeech,
        files: inout [String: Data],
        context: CaptureContext,
        offloaded: OffloadedMedia?
    ) async throws -> (Data?, isUnreached: Bool) {
        let database = context.database
        let segment = wanted.segment
        do {
            guard let id = segment.id,
                try wanted.isCurrent(in: database)
            else { return (nil, false) }
            if files[segment.file] == nil {
                try await offloaded?.ensure(segment.file) {
                    try database.audioSegments.segment(id: id) == segment
                }
                try Task.checkCancellation()
                files[segment.file] = try context.mediaFiles.store().read(segment.file)
            }
            guard let bytes = files[segment.file] else { return (nil, false) }
            let clip = try await BoundedAudio.clip(data: bytes, range: wanted.range)
            guard try wanted.isCurrent(in: database)
            else { return (nil, false) }
            return (clip, false)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return (nil, DriveProblem.isOffline(error))
        }
    }
}
