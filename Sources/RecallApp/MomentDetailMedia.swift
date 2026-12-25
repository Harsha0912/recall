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
    var opening = 0

    func nearbyTranscripts(for item: SearchItem) -> [TranscriptRecord] {
        guard case .audio(let selected) = item.source else { return transcripts }
        return transcripts.filter { record in
            var neighbor = record
            if let id = selected.id, record.id == id { neighbor.speaker = selected.speaker }
            return neighbor != selected
        }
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
        if case .screen(let moment) = item.source {
            let saved = try await frames(for: moment, database: context.database)
            snapshot.frames = saved
            snapshot.opening =
                await opening(in: saved, for: moment, database: context.database) ?? 0
        }
        let present = try await snapshot.present(with: item, database: context.database)
        guard present.has(item.source) else { throw CocoaError(.fileNoSuchFile) }
        snapshot.keep(present)
        return snapshot
    }

    @concurrent
    func present(with item: SearchItem, showing shown: UUID? = nil, database: RecallDatabase)
        async throws -> PresentRows
    {
        var screens = moments.map(\.id)
        var speech = transcripts.compactMap(\.id)
        if let shown { screens.append(shown) }
        switch item.source {
        case .screen(let moment): screens.append(moment.id)
        case .audio(let record): if let id = record.id { speech.append(id) }
        }
        return try database.present(moments: screens, transcripts: speech)
    }

    mutating func keep(_ present: PresentRows) {
        moments.removeAll { !present.has($0) }
        transcripts.removeAll { !present.has($0) }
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
        guard try TimelineEvidence.checkSaved(.screen(moment), database: database) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return MomentDetailTimeline.frames(frames, near: moment.timestamp)
    }

    @concurrent
    static func opening(in frames: [FrameRecord], for moment: Moment, database: RecallDatabase)
        async -> Int?
    {
        guard !frames.isEmpty else { return nil }
        let start = moment.timestamp
        let reach = MomentDetailTimeline.firstPictureDelay + MomentDetailTimeline.unreadPageLimit
        guard
            let times = try? database.moments.pageTimes(
                of: moment.id,
                from: start,
                to: start.addingTimeInterval(reach)
            )
        else { return MomentDetailTimeline.opening(in: frames, at: start, next: start) }
        return MomentDetailTimeline.opening(
            in: frames,
            at: start,
            seenUntil: times.lastChange,
            next: times.next
        )
    }
}

enum MomentDetailTimeline {
    static let firstPictureDelay: TimeInterval = 5
    static let unreadPageLimit: TimeInterval = 10

    static func frames(_ frames: [FrameRecord], near time: Date) -> [FrameRecord] {
        let ordered = frames.sorted { $0.capturedAt < $1.capturedAt }
        guard let anchor = nearest(in: ordered, to: time),
            abs(ordered[anchor].capturedAt.timeIntervalSince(time)) <= 30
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

    static func opening(
        in frames: [FrameRecord],
        at time: Date,
        seenUntil: Date? = nil,
        next: Date? = nil
    ) -> Int? {
        guard let closest = nearest(in: frames, to: time) else { return nil }
        let soonAfter = frames.indices.filter { index in
            let frame = frames[index]
            guard frame.displayID == frames[closest].displayID,
                (0...firstPictureDelay).contains(frame.capturedAt.timeIntervalSince(time))
            else { return false }
            if let seenUntil, frame.capturedAt <= seenUntil { return true }
            guard let next else { return true }
            return next.timeIntervalSince(frame.capturedAt) >= unreadPageLimit
        }
        return soonAfter.min { frames[$0].capturedAt < frames[$1].capturedAt } ?? closest
    }

    private static func nearest(in frames: [FrameRecord], to time: Date) -> Int? {
        frames.indices.min {
            abs(frames[$0].capturedAt.timeIntervalSince(time))
                < abs(frames[$1].capturedAt.timeIntervalSince(time))
        }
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
            guard
                let bytes = MemoryMovieFrame.bytes(
                    from: read.requestedOffset,
                    current: read.currentOffset,
                    length: read.requestedLength,
                    toEnd: read.requestsAllDataToEndOfResource,
                    of: data.count
                )
            else {
                request.finishLoading(with: CocoaError(.fileReadCorruptFile))
                return true
            }
            read.respond(with: data.subdata(in: bytes))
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

    func forgetDeleted(in database: RecallDatabase) {
        guard let segment = cached?.segment, let id = segment.id,
            let saved = try? database.video.segment(id: id), saved == segment
        else {
            cached = nil
            return
        }
    }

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
