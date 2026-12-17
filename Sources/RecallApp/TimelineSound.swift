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
    private var playback: PreviewAudioGate.Playback?

    init(clip: Data) throws {
        player = try AVAudioPlayer(data: clip)
        guard player.duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
    }

    var duration: TimeInterval { player.duration }

    func play(from offset: TimeInterval) -> Bool {
        stop()
        let player = self.player
        player.currentTime = min(max(offset, 0), player.duration)
        playback = PreviewAudioGate.shared.start { player.play() }
        return playback != nil
    }

    func stop() {
        player.pause()
        playback = nil
    }
}

struct TimelineChanged: Error {}

struct TimelineClip: Sendable {
    let source: TimelineSource
    let data: Data?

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
            let data = try await clip(wanted, files: &files, context: context, offloaded: offloaded)
            guard try TimelineEvidence.stored(item.source, database: database) == item.source
            else { throw TimelineChanged() }
            clips.append(TimelineClip(source: source, data: data))
        }
        return clips
    }

    private static func clip(
        _ wanted: TimelineSpeech,
        files: inout [String: Data],
        context: CaptureContext,
        offloaded: OffloadedMedia?
    ) async throws -> Data? {
        let database = context.database
        let segment = wanted.segment
        do {
            guard let id = segment.id,
                try TimelineEvidence.speech(for: wanted.record, database: database) == wanted
            else { return nil }
            if files[segment.file] == nil {
                try await offloaded?.ensure(segment.file) {
                    try database.audioSegments.segment(id: id) == segment
                }
                try Task.checkCancellation()
                files[segment.file] = try context.mediaFiles.store().read(segment.file)
            }
            guard let bytes = files[segment.file] else { return nil }
            let clip = try await BoundedAudio.clip(data: bytes, range: wanted.range)
            guard try TimelineEvidence.speech(for: wanted.record, database: database) == wanted
            else { return nil }
            return clip
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }
}
