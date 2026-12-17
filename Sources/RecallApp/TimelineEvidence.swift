import Foundation
import RecallCore
import RecallKit
import RecallStorage

enum TimelineMissing: Equatable, Sendable {
    case unsupported
    case deleted
    case changed

    var message: String {
        switch self {
        case .unsupported: "This moment has no saved time span, so it cannot be played."
        case .deleted: "This moment is no longer available."
        case .changed: "This moment changed after the search. Search again to view it."
        }
    }
}

struct TimelineFrame: Equatable, Sendable {
    let record: FrameRecord
    let momentID: UUID
}

struct TimelineSpeech: Equatable, Sendable {
    let record: TranscriptRecord
    let segment: AudioSegment
    let range: ClosedRange<TimeInterval>
}

struct TimelineLine: Identifiable, Equatable, Sendable {
    let source: TimelineSource
    let start: Date
    let title: String
    let text: String

    var id: TimelineSource { source }
}

struct TimelineUnavailable: Identifiable, Equatable, Sendable {
    let id: Int
    let track: TimelineTrack
    let time: Date
    let reason: TimelineMissing
}

struct TimelineEvidence: Sendable {
    var selection: TimelineSelection
    var lines: [TimelineLine]
    var frames: [[TimelineFrame]]
    var speech: [TimelineSource: TimelineSpeech]
    var unavailable: [TimelineUnavailable]

    static func stored(_ source: SearchItem.Source, database: RecallDatabase) throws
        -> SearchItem.Source?
    {
        switch source {
        case .screen(let moment):
            guard let rowID = try database.moments.rowID(for: moment.id) else { return nil }
            return try database.moments.moments(rowIDs: [rowID])[rowID].map { .screen($0) }
        case .audio(let record):
            guard let id = record.id else { return nil }
            return try database.transcripts.segments(ids: [id])[id].map { .audio($0) }
        }
    }

    static func speech(for record: TranscriptRecord, database: RecallDatabase) throws
        -> TimelineSpeech?
    {
        guard let id = record.audioSegmentID,
            let segment = try database.audioSegments.segment(id: id),
            let range = MomentDetailTimeline.audioRange(
                record: record,
                segment: segment,
                duration: segment.endedAt.timeIntervalSince(segment.startedAt)
            )
        else { return nil }
        return TimelineSpeech(record: record, segment: segment, range: range)
    }

    @concurrent
    static func load(items: [SearchItem], context: CaptureContext) async throws -> Self {
        try Task.checkCancellation()
        let database = context.database
        let resolved = TimelineSelection.periods(from: items)
        var unavailable: [TimelineUnavailable] = []
        func withhold(_ item: SearchItem, _ reason: TimelineMissing) {
            let track: TimelineTrack =
                switch item.source {
                case .screen: .screen
                case .audio(let record): record.stream == .mic ? .microphone : .system
                }
            unavailable.append(
                TimelineUnavailable(
                    id: unavailable.count,
                    track: track,
                    time: item.time,
                    reason: reason
                )
            )
        }
        for item in items where TimelinePeriod(item) == nil { withhold(item, .unsupported) }

        var kept: [TimelinePeriod] = []
        for period in resolved.kept {
            try Task.checkCancellation()
            guard let current = try Self.stored(period.item.source, database: database) else {
                withhold(period.item, .deleted)
                continue
            }
            guard current == period.item.source else {
                withhold(period.item, .changed)
                continue
            }
            kept.append(period)
        }

        let selection = TimelineSelection(periods: kept)
        var audio: [TimelineSource: TimelineSpeech] = [:]
        var frames: [[TimelineFrame]] = []
        for stretch in selection.stretches {
            var found: [FrameRecord] = []
            for period in stretch.periods {
                try Task.checkCancellation()
                switch period.item.source {
                case .screen(let moment):
                    guard let rowID = try database.moments.rowID(for: moment.id) else { continue }
                    let linked = try database.video.frames(forMomentRowID: rowID)
                    let inside = linked.filter { $0.capturedAt < stretch.end }
                    found += inside.isEmpty ? Array(linked.prefix(1)) : inside
                case .audio(let record):
                    audio[period.source] = try Self.speech(for: record, database: database)
                }
            }
            frames.append(try Self.shown(found, database: database))
        }
        return Self(
            selection: selection,
            lines: selection.periods.map { Self.line($0) },
            frames: frames,
            speech: audio,
            unavailable: unavailable
        )
    }

    private static func shown(_ found: [FrameRecord], database: RecallDatabase) throws
        -> [TimelineFrame]
    {
        var seen = Set<Int64>()
        let unique = found.filter { frame in
            guard let id = frame.id, frame.momentRowID != nil else { return false }
            return seen.insert(id).inserted
        }
        let moments = try database.moments.moments(
            rowIDs: Array(Set(unique.compactMap(\.momentRowID)))
        )
        let linked = unique.compactMap { frame in
            frame.momentRowID.flatMap { moments[$0] }.map {
                TimelineFrame(record: frame, momentID: $0.id)
            }
        }
        let counts = Dictionary(grouping: linked, by: \.record.displayID).mapValues(\.count)
        guard
            let display = counts.max(by: { a, b in
                a.value != b.value ? a.value < b.value : a.key > b.key
            })?.key
        else { return [] }
        return linked.filter { $0.record.displayID == display }.sorted {
            $0.record.capturedAt < $1.record.capturedAt
        }
    }

    private static func line(_ period: TimelinePeriod) -> TimelineLine {
        switch period.item.source {
        case .screen(let moment):
            let name = moment.appName.isEmpty ? "Screen" : moment.appName
            return TimelineLine(
                source: period.source,
                start: period.start,
                title: moment.windowTitle.isEmpty || moment.windowTitle == name
                    ? name : "\(name) · \(moment.windowTitle)",
                text: moment.text
            )
        case .audio(let record):
            let track = period.source.track.name
            return TimelineLine(
                source: period.source,
                start: period.start,
                title: record.speaker.map { "\($0) · \(track)" } ?? track,
                text: record.text
            )
        }
    }

    func frame(at place: TimelinePlace) -> TimelineFrame? {
        guard frames.indices.contains(place.stretch) else { return nil }
        let candidates = frames[place.stretch]
        return candidates.last { $0.record.capturedAt <= place.time } ?? candidates.first
    }

    func line(at place: TimelinePlace) -> TimelineSource? {
        guard selection.stretches.indices.contains(place.stretch) else { return nil }
        let periods = selection.stretches[place.stretch].periods
        let started = periods.filter { $0.start <= place.time }
        let current = started.last { $0.contains(place.time) } ?? started.max { $0.end < $1.end }
        return (current ?? periods.first)?.source
    }
}
