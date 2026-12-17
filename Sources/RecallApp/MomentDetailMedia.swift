import AVFoundation
import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage
import UniformTypeIdentifiers

struct MomentDetailSnapshot: Sendable {
    var moments: [Moment]
    var transcripts: [TranscriptRecord]
    var frames: [FrameRecord] = []
    var selectedTranscript: TranscriptRecord?

    func nearbyTranscripts(for item: SearchItem) -> [TranscriptRecord] {
        guard case .audio(let selected) = item.source else { return transcripts }
        return transcripts.filter { !Self.matches($0, selected) }
    }

    private static func matches(_ current: TranscriptRecord, _ selected: TranscriptRecord) -> Bool {
        guard let id = selected.id, current.id == id else { return current == selected }
        var expected = selected
        expected.speaker = current.speaker
        if current.audioSegmentID == nil { expected.audioSegmentID = nil }
        return current == expected
    }

    @concurrent
    static func load(item: SearchItem, context: CaptureContext) async throws -> Self {
        try Task.checkCancellation()
        let start = item.time.addingTimeInterval(-120)
        let end = item.time.addingTimeInterval(120)
        let store = context.database.moments
        let speech = context.database.transcripts
        let before = try store.moments(from: start, to: item.time, limit: 6, newestFirst: true)
        let after = try store.moments(from: item.time, to: end, limit: 6)
        var seen = Set<UUID>()
        let moments = (before + after).filter { seen.insert($0.id).inserted }.sorted {
            abs($0.timestamp.timeIntervalSince(item.time))
                < abs($1.timestamp.timeIntervalSince(item.time))
        }
        let earlier = try speech.segments(
            from: start,
            to: item.time,
            limit: 6,
            newestFirst: true,
            withTextOnly: true
        )
        let later = try speech.segments(
            from: item.time,
            to: end,
            limit: 6,
            withTextOnly: true
        )
        let transcripts = (earlier + later.filter { !earlier.contains($0) }).sorted {
            abs($0.startedAt.timeIntervalSince(item.time))
                < abs($1.startedAt.timeIntervalSince(item.time))
        }
        var snapshot = Self(moments: moments, transcripts: transcripts)
        switch item.source {
        case .screen(let moment):
            snapshot.frames = try await frames(for: moment, database: context.database)
        case .audio(let selected):
            snapshot.selectedTranscript = try currentTranscript(
                selected,
                database: context.database
            )
        }
        return snapshot
    }

    private static func currentTranscript(_ selected: TranscriptRecord, database: RecallDatabase)
        throws
        -> TranscriptRecord
    {
        guard let id = selected.id, let current = try database.transcripts.segments(ids: [id])[id],
            matches(current, selected)
        else { throw CocoaError(.fileNoSuchFile) }
        return current
    }

    @concurrent
    static func audioSelection(for record: TranscriptRecord, database: RecallDatabase) async throws
        -> (record: TranscriptRecord, segment: AudioSegment?)
    {
        let segment = try record.audioSegmentID.flatMap {
            try database.audioSegments.segment(id: $0)
        }
        let current = try currentTranscript(record, database: database)
        return (current, current.audioSegmentID == nil ? nil : segment)
    }

    @concurrent
    static func frames(for moment: Moment, database: RecallDatabase) async throws -> [FrameRecord] {
        try Task.checkCancellation()
        guard let rowID = try database.moments.rowID(for: moment.id) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try Task.checkCancellation()
        let frames = try database.video.frames(
            forMomentRowID: rowID,
            from: moment.timestamp.addingTimeInterval(-120),
            to: moment.timestamp.addingTimeInterval(120)
        )
        if !frames.isEmpty, try database.moments.rowID(for: moment.id) != rowID {
            throw CocoaError(.fileNoSuchFile)
        }
        return MomentDetailTimeline.frames(frames, near: moment.timestamp)
    }
}

enum MomentDetailTimeline {
    static func frames(_ frames: [FrameRecord], near time: Date) -> [FrameRecord] {
        let ordered = frames.sorted { $0.capturedAt < $1.capturedAt }
        guard
            let anchor = ordered.indices.min(by: {
                abs(ordered[$0].capturedAt.timeIntervalSince(time))
                    < abs(ordered[$1].capturedAt.timeIntervalSince(time))
            }), abs(ordered[anchor].capturedAt.timeIntervalSince(time)) <= 30
        else { return [] }
        let display = ordered[anchor].displayID
        let sameDisplay = ordered.filter { $0.displayID == display }
        guard let center = sameDisplay.firstIndex(of: ordered[anchor]) else { return [] }
        var first = center
        var last = center
        while first > 0,
            sameDisplay[first].capturedAt.timeIntervalSince(sameDisplay[first - 1].capturedAt) <= 30
        { first -= 1 }
        while last + 1 < sameDisplay.count,
            sameDisplay[last + 1].capturedAt.timeIntervalSince(sameDisplay[last].capturedAt) <= 30
        { last += 1 }
        return Array(sameDisplay[first...last])
    }

    static func audioRange(record: TranscriptRecord, segment: AudioSegment, duration: TimeInterval)
        -> ClosedRange<TimeInterval>?
    {
        guard duration.isFinite, duration > 0, segment.stream == record.stream,
            segment.id == record.audioSegmentID,
            record.startedAt >= segment.startedAt, record.startedAt < segment.endedAt,
            record.endedAt > record.startedAt
        else { return nil }
        let start = record.startedAt.timeIntervalSince(segment.startedAt)
        let end = min(
            record.endedAt.timeIntervalSince(segment.startedAt),
            segment.endedAt.timeIntervalSince(segment.startedAt),
            duration
        )
        guard start < end else { return nil }
        return start...end
    }
}

final class MomentDetailMemoryMovie: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let data: Data

    init(data: Data) { self.data = data }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        if let info = request.contentInformationRequest {
            info.contentType = UTType.mpeg4Movie.identifier
            info.contentLength = Int64(data.count)
            info.isByteRangeAccessSupported = true
        }
        if let read = request.dataRequest {
            let offset = read.currentOffset > 0 ? read.currentOffset : read.requestedOffset
            guard offset >= 0, offset <= Int64(data.count) else {
                request.finishLoading(with: CocoaError(.fileReadCorruptFile))
                return true
            }
            let start = Int(offset)
            let requestedEnd = read.requestedOffset + Int64(read.requestedLength)
            let end =
                read.requestsAllDataToEndOfResource
                ? data.count : Int(min(Int64(data.count), max(offset, requestedEnd)))
            read.respond(with: data.subdata(in: start..<end))
        }
        request.finishLoading()
        return true
    }

    func image(at offset: Int, elapsed: TimeInterval) async throws -> CGImage {
        try Task.checkCancellation()
        guard let url = URL(string: "recall-memory://preview/movie.mp4") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(
            self,
            queue: DispatchQueue(label: "recall.preview.memory")
        )
        let image = try await ExactFrameImage.image(
            in: asset,
            milliseconds: offset,
            elapsed: elapsed,
            preview: true
        )
        return withExtendedLifetime(self) { image }
    }
}

actor MomentMovieReader {
    private var cached: (segment: VideoSegment, movie: MomentDetailMemoryMovie)?

    func image(
        frame: FrameRecord,
        momentID: UUID,
        context: CaptureContext,
        offloaded: OffloadedMedia? = nil
    ) async throws -> CGImage {
        try Task.checkCancellation()
        let database = context.database
        guard let id = frame.id, let rowID = frame.momentRowID,
            try database.moments.rowID(for: momentID) == rowID,
            try database.video.frame(id: id) == frame,
            let segment = try database.video.segment(id: frame.videoSegmentID),
            frame.offsetMilliseconds >= 0, frame.capturedAt >= segment.startedAt,
            frame.capturedAt <= segment.endedAt
        else { throw CocoaError(.fileNoSuchFile) }
        try ExactFrameImage.validate(frame, segment: segment, database: database)
        let movie: MomentDetailMemoryMovie
        if let cached, cached.segment == segment {
            movie = cached.movie
        } else {
            cached = nil
            try Task.checkCancellation()
            try await offloaded?.ensure(segment.file) {
                guard try database.video.frame(id: id) == frame,
                    try database.moments.rowID(for: momentID) == rowID
                else { return false }
                return try database.video.segment(id: frame.videoSegmentID) == segment
            }
            try Task.checkCancellation()
            let bytes = try context.mediaFiles.store().read(segment.file)
            movie = MomentDetailMemoryMovie(data: bytes)
            cached = (segment, movie)
        }
        let image = try await movie.image(
            at: frame.offsetMilliseconds,
            elapsed: frame.capturedAt.timeIntervalSince(segment.startedAt)
        )
        try Task.checkCancellation()
        guard try database.video.frame(id: id) == frame,
            try database.moments.rowID(for: momentID) == rowID,
            try database.video.segment(id: frame.videoSegmentID) == segment
        else { throw CocoaError(.fileNoSuchFile) }
        try ExactFrameImage.validate(frame, segment: segment, database: database)
        return image
    }
}
