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
    let momentStart: Date
    var until: Date?
}

struct TimelineSpeech: Equatable, Sendable {
    let record: TranscriptRecord
    let segment: AudioSegment
    let range: ClosedRange<TimeInterval>
    var window: RecentReplayWindow? = nil

    func clipped(to window: RecentReplayWindow) -> TimelineSpeech? {
        let from = max(record.startedAt, window.start)
        let to = min(record.endedAt, window.end)
        let lower = range.lowerBound + from.timeIntervalSince(record.startedAt)
        let upper = min(range.lowerBound + to.timeIntervalSince(record.startedAt), range.upperBound)
        guard lower < upper else { return nil }
        return TimelineSpeech(
            record: record,
            segment: segment,
            range: lower...upper,
            window: window
        )
    }

    func isCurrent(in database: RecallDatabase) throws -> Bool {
        guard let id = record.id,
            try database.transcripts.segments(ids: [id])[id] == record,
            let fresh = try TimelineEvidence.speech(for: record, database: database)
        else { return false }
        return (window.map { fresh.clipped(to: $0) } ?? fresh) == self
    }
}

struct TimelineLine: Identifiable, Equatable, Sendable {
    let source: TimelineSource
    let start: Date
    let title: String
    let text: String
    var gist = ""

    var id: TimelineSource { source }
}

struct TimelineUnavailable: Identifiable, Equatable, Sendable {
    let id: Int
    let track: TimelineTrack
    let time: Date
    let reason: TimelineMissing
}

struct TimelineScreen: Equatable, Sendable {
    let stretch: TimelineStretch
    let frames: [TimelineFrame]

    var leadIn: TimelineStretch {
        TimelineStretch(
            start: stretch.start.addingTimeInterval(-TimelineStretch.instantDwell),
            end: stretch.end,
            periods: TimelineSelection.ordered(stretch.periods),
            bounded: true
        )
    }

    func frame(at time: Date) -> TimelineFrame? {
        guard stretch.start <= time, time <= stretch.end else { return nil }
        let within = TimelineStretch(
            start: stretch.start,
            end: stretch.end,
            periods: stretch.periods.filter { $0.start >= stretch.start },
            bounded: true
        )
        if let inside = TimelineEvidence.frame(frames, at: time, in: within, holdingText: false) {
            return inside
        }
        let carried = TimelineEvidence.frame(frames, at: time, in: leadIn, holdingText: false)
        guard let carried, carried.record.capturedAt < stretch.start else { return nil }
        return carried
    }
}

struct TimelineEvidence: Sendable {
    var selection: TimelineSelection
    var lines: [TimelineLine]
    var frames: [[TimelineFrame]]
    var speech: [TimelineSource: TimelineSpeech]
    var unavailable: [TimelineUnavailable]
    var saving: Set<Int> = []
    var spoken: [Int: TimelineStretch] = [:]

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

    static func isSaved(_ source: SearchItem.Source, database: RecallDatabase) -> Bool {
        (try? checkSaved(source, database: database)) ?? false
    }

    static func checkSaved(_ source: SearchItem.Source, database: RecallDatabase) throws -> Bool {
        try database.present([source]).has(source)
    }

    static func isSame(_ found: SearchItem.Source, as item: SearchItem.Source) -> Bool {
        switch (found, item) {
        case (.screen(let new), .screen(let old)): new.id == old.id
        case (.audio(let new), .audio(let old)): new.isSameSpeech(as: old)
        default: false
        }
    }

    static func continues(_ current: SearchItem.Source, from original: SearchItem.Source) -> Bool {
        switch (original, current) {
        case (.screen(let old), .screen(let new)):
            return new.id == old.id && new.timestamp == old.timestamp
                && new.appName == old.appName && new.bundleID == old.bundleID
                && new.source == old.source
                && (new.updatedAt ?? new.timestamp) >= (old.updatedAt ?? old.timestamp)
        case (.audio(let old), .audio(var new)):
            new.speaker = old.speaker
            return new == old && new.audioSegmentID != nil && !new.text.isEmpty
        default:
            return false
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
    static func load(
        items: [SearchItem],
        context: CaptureContext,
        window: RecentReplayWindow? = nil
    ) async throws -> Self {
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
                var item = period.item
                item.source = current
                if let window, Self.continues(current, from: period.item.source),
                    let fresh = TimelinePeriod(item), fresh.source == period.source,
                    fresh.clipped(to: window) != nil
                {
                    kept.append(fresh)
                } else {
                    withhold(period.item, .changed)
                }
                continue
            }
            kept.append(period)
        }

        let selection =
            window.map { TimelineSelection(window: $0, periods: kept) }
            ?? TimelineSelection(periods: kept)
        var audio: [TimelineSource: TimelineSpeech] = [:]
        for period in selection.periods {
            try Task.checkCancellation()
            if case .audio(let record) = period.item.source {
                let speech = try Self.speech(for: record, database: database)
                audio[period.source] = window.map { speech?.clipped(to: $0) } ?? speech
            }
        }
        var frames = try selection.stretches.map {
            try Self.frames(in: $0, database: database, verify: false)
        }
        var spoken: [Int: TimelineStretch] = [:]
        if window == nil {
            for (index, stretch) in selection.stretches.enumerated()
            where !stretch.periods.contains(where: Self.isScreen) {
                let screen = try await Self.screen(
                    during: RecentReplayWindow(start: stretch.start, end: stretch.end),
                    context: context
                )
                spoken[index] = screen.stretch
                frames[index] = screen.frames
            }
        }
        return Self(
            selection: selection,
            lines: selection.periods.map { Self.line($0) },
            frames: frames,
            speech: audio,
            unavailable: unavailable,
            spoken: spoken
        )
    }

    static let reach: TimeInterval = 120
    static let neighbors = 300

    @concurrent
    static func surroundings(of item: SearchItem, context: CaptureContext) async throws
        -> [SearchItem]
    {
        let span = RecentReplayWindow(
            start: item.source.span.lowerBound.addingTimeInterval(-reach),
            end: item.source.span.upperBound.addingTimeInterval(reach)
        )
        let found = try await RecentReplayWindow.items(
            in: span,
            context: context,
            withoutAudio: true
        )
        let chosen = found.first { isSame($0.source, as: item.source) } ?? item
        let near = found.filter { $0.rowKey != item.rowKey }
            .sorted {
                abs($0.time.timeIntervalSince(item.time))
                    < abs($1.time.timeIntervalSince(item.time))
            }
        return ([chosen] + near.prefix(neighbors)).sorted { $0.time < $1.time }
    }

    @concurrent
    static func screen(during window: RecentReplayWindow, context: CaptureContext) async throws
        -> TimelineScreen
    {
        func screens(_ span: RecentReplayWindow) async throws -> [TimelinePeriod] {
            let items = try await RecentReplayWindow.items(in: span, context: context)
            return TimelineSelection.ordered(
                items.compactMap { item -> TimelinePeriod? in
                    guard case .screen = item.source else { return nil }
                    return TimelinePeriod(item)?.clipped(to: span)
                }
            )
        }
        let inside = try await screens(window)
        guard window.duration > 0 else {
            return TimelineScreen(
                stretch: TimelineStretch(
                    start: window.start,
                    end: window.end,
                    periods: inside,
                    bounded: true
                ),
                frames: []
            )
        }
        let before = try await screens(
            RecentReplayWindow(
                start: window.start.addingTimeInterval(-2 * TimelineStretch.instantDwell),
                end: window.start
            )
        )
        let stretch = TimelineStretch(
            start: window.start,
            end: window.end,
            periods: inside + before,
            bounded: true
        )
        let database = context.database
        let own = TimelineStretch(
            start: window.start,
            end: window.end,
            periods: inside,
            bounded: true
        )
        let near = RecentReplayWindow(
            start: window.start.addingTimeInterval(-TimelineStretch.instantDwell),
            end: window.start
        )
        let reach = TimelineStretch(
            start: near.start,
            end: window.end,
            periods: TimelineSelection.ordered(inside + before.compactMap { $0.clipped(to: near) }),
            bounded: true
        )
        let during = try frames(in: own, database: database, verify: false, strict: true)
        let lead = try frames(in: reach, database: database, verify: false, strict: true)
            .filter { $0.record.capturedAt < window.start }
        let ids = Set(during.compactMap(\.record.id))
        let extra = lead.filter { frame in frame.record.id.map { !ids.contains($0) } ?? false }
        let found = (during + extra)
            .sorted {
                $0.record.capturedAt != $1.record.capturedAt
                    ? $0.record.capturedAt < $1.record.capturedAt
                    : ($0.record.id ?? 0) < ($1.record.id ?? 0)
            }
        return TimelineScreen(stretch: stretch, frames: Self.showable(found, in: stretch))
    }

    private static func showable(_ frames: [TimelineFrame], in stretch: TimelineStretch)
        -> [TimelineFrame]
    {
        let dwell = TimelineStretch.instantDwell
        let screen = TimelineScreen(stretch: stretch, frames: frames)
        let edges = stretch.periods.filter(isScreen).flatMap { period in
            [period.start, period.isInstant ? period.start.addingTimeInterval(dwell) : period.end]
        }
        return frames.filter { frame in
            let first = max(frame.record.capturedAt, stretch.start)
            let last = min(frame.record.capturedAt.addingTimeInterval(dwell), stretch.end)
            let times = [first] + edges.filter { $0 > first && $0 <= last }
            return times.contains { screen.frame(at: $0) == frame }
        }
    }

    private static func isScreen(_ period: TimelinePeriod) -> Bool {
        if case .screen = period.source { true } else { false }
    }

    static let recentLimit: TimeInterval = 6 * 60

    static func recent(_ selection: TimelineSelection, now: Date) -> Set<Int> {
        guard
            let last = selection.stretches.indices.last(where: {
                newest(in: selection.stretches[$0]) != nil
            }),
            let screen = newest(in: selection.stretches[last]),
            now.timeIntervalSince(screen.end) < recentLimit
        else { return [] }
        return [last]
    }

    static func newest(in stretch: TimelineStretch) -> TimelinePeriod? {
        stretch.periods
            .filter { if case .screen = $0.source { true } else { false } }
            .max { $0.start < $1.start }
    }

    @concurrent
    static func probe(_ stretch: TimelineStretch, context: CaptureContext) async throws -> Int {
        guard let newest = newest(in: stretch), case .screen(let moment) = newest.item.source
        else { return 0 }
        let database = context.database
        guard try Self.stored(newest.item.source, database: database) == newest.item.source,
            let rowID = try database.moments.rowID(for: moment.id)
        else { throw TimelineChanged() }
        return try database.video.frames(forMomentRowID: rowID).count
    }

    @concurrent
    static func frames(in stretches: [Int: TimelineStretch], context: CaptureContext)
        async throws -> [Int: [TimelineFrame]?]
    {
        var found: [Int: [TimelineFrame]?] = [:]
        for (index, stretch) in stretches {
            do {
                found[index] = try Self.frames(
                    in: stretch,
                    database: context.database,
                    verify: true
                )
            } catch is TimelineChanged {
                found[index] = .some(nil)
            }
        }
        return found
    }

    private static func frames(
        in stretch: TimelineStretch,
        database: RecallDatabase,
        verify: Bool,
        strict: Bool = false
    ) throws -> [TimelineFrame] {
        var found: [FrameRecord] = []
        for period in stretch.periods {
            try Task.checkCancellation()
            guard case .screen(let moment) = period.item.source else { continue }
            if verify, try Self.stored(period.item.source, database: database) != period.item.source
            {
                continue
            }
            guard let rowID = try database.moments.rowID(for: moment.id) else { continue }
            let linked = try database.video.frames(forMomentRowID: rowID)
            guard stretch.bounded else {
                let inside = linked.filter { $0.capturedAt < stretch.end }
                found += inside.isEmpty ? Array(linked.prefix(1)) : inside
                continue
            }
            let inside = linked.filter {
                $0.capturedAt >= stretch.start && $0.capturedAt < stretch.end
            }
            let spansStart = moment.timestamp < stretch.start && period.start == stretch.start
            found += (spansStart ? linked.filter { $0.capturedAt < stretch.start } : []) + inside
        }
        if stretch.bounded {
            let saved = try database.video.frames(from: stretch.start, to: stretch.end)
            let carried = Dictionary(
                grouping: found.filter { $0.capturedAt < stretch.start },
                by: \.momentRowID
            ).values.compactMap { group in group.max { $0.capturedAt < $1.capturedAt } }
            let recent = carried.filter {
                stretch.start.timeIntervalSince($0.capturedAt) < TimelineStretch.instantDwell
            }
            let open = strict ? recent + saved : Self.uncovered(saved, in: stretch)
            let ids = Set(open.compactMap(\.id))
            let kept = strict ? [] : found.filter { $0.id.map { !ids.contains($0) } ?? false }
            found = kept + (try Self.vetted(open, among: carried + saved, database: database))
        }
        return try Self.shown(
            found,
            database: database,
            from: stretch.bounded ? stretch.start : nil
        )
    }

    private static func shown(_ found: [FrameRecord], database: RecallDatabase, from start: Date?)
        throws -> [TimelineFrame]
    {
        var seen = Set<Int64>()
        let unique = found.filter { frame in
            guard let id = frame.id, frame.momentRowID != nil else { return false }
            return seen.insert(id).inserted
        }
        let moments = try database.moments.moments(
            rowIDs: Array(Set(unique.compactMap(\.momentRowID)))
        )
        var ends: [Int64: Date] = [:]
        for id in Set(unique.map(\.videoSegmentID)) {
            ends[id] = try database.video.segment(id: id)?.endedAt
        }
        let linked = unique.compactMap { frame in
            frame.momentRowID.flatMap { moments[$0] }.map {
                TimelineFrame(
                    record: frame,
                    momentID: $0.id,
                    momentStart: $0.timestamp,
                    until: ends[frame.videoSegmentID]
                )
            }
        }
        let groups = Dictionary(grouping: linked, by: \.momentID).values
        return groups.flatMap { Self.onBusiestDisplay($0, from: start) }.sorted {
            $0.record.capturedAt != $1.record.capturedAt
                ? $0.record.capturedAt < $1.record.capturedAt
                : ($0.record.id ?? 0) < ($1.record.id ?? 0)
        }
    }

    private static func onBusiestDisplay(_ frames: [TimelineFrame], from start: Date?)
        -> [TimelineFrame]
    {
        let inside =
            start.map { start in frames.filter { $0.record.capturedAt >= start } } ?? frames
        let counts = Dictionary(grouping: inside.isEmpty ? frames : inside, by: \.record.displayID)
            .mapValues(\.count)
        guard
            let display = counts.max(by: { a, b in
                a.value != b.value ? a.value < b.value : a.key > b.key
            })?.key
        else { return [] }
        let kept = frames.filter { $0.record.displayID == display }
        guard let start else { return kept }
        let carried = kept.filter { $0.record.capturedAt < start }
            .max { $0.record.capturedAt < $1.record.capturedAt }
        return (carried.map { [$0] } ?? []) + kept.filter { $0.record.capturedAt >= start }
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
                text: moment.text,
                gist: CapturedText.gist(of: moment.text)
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
        guard frames.indices.contains(place.stretch),
            selection.stretches.indices.contains(place.stretch)
        else { return nil }
        let candidates = frames[place.stretch]
        if let spoken = spoken[place.stretch] {
            return TimelineScreen(stretch: spoken, frames: candidates).frame(at: place.time)
        }
        let stretch = selection.stretches[place.stretch]
        if stretch.bounded {
            return Self.frame(candidates, at: place.time, in: stretch, holdingText: true)
        }
        let latest = candidates.last {
            $0.record.capturedAt <= place.time && $0.momentStart <= place.time
        }
        let newest = stretch.periods
            .filter { period in
                let here =
                    period.contains(place.time)
                    || (place.time == stretch.end && period.end == stretch.end)
                    || (period.isInstant && abs(place.time.timeIntervalSince(period.start)) < 0.001)
                guard here, case .screen = period.source else { return false }
                return true
            }
            .max { $0.start < $1.start }
        guard let newest, case .screen(let id) = newest.source else { return latest }
        if let latest, latest.momentID == id || latest.record.capturedAt >= newest.start {
            return latest
        }
        let own = candidates.filter { $0.momentID == id }
        return own.last { $0.record.capturedAt <= place.time } ?? own.first
    }

    private static func vetted(
        _ frames: [FrameRecord],
        among saved: [FrameRecord],
        database: RecallDatabase
    ) throws -> [FrameRecord] {
        var owned: [Int64: [FrameRecord]] = [:]
        for frame in frames {
            if let rowID = frame.momentRowID { owned[rowID, default: []].append(frame) }
        }
        let times = frames.map(\.capturedAt)
        guard !owned.isEmpty, let first = times.min(), let last = times.max() else { return [] }
        var displays: [Int64: Set<UInt32>] = [:]
        for frame in saved {
            guard let rowID = frame.momentRowID else { continue }
            displays[rowID, default: []].insert(frame.displayID)
        }
        let owners = try database.moments.moments(rowIDs: Array(owned.keys))
        let away = try database.moments.awayStretches(
            from: first.addingTimeInterval(-MomentStore.onScreenLimit),
            to: last.addingTimeInterval(1)
        )
        let allowance = PendingMediaRows.momentLinkAllowance
        var kept: [FrameRecord] = []
        for (rowID, group) in owned {
            try Task.checkCancellation()
            guard let owner = owners[rowID], displays[rowID]?.count == 1,
                let newest = group.map(\.capturedAt).max(),
                try database.moments.rowID(atOrBefore: newest.addingTimeInterval(allowance))
                    == rowID
            else { continue }
            let seen = max(owner.updatedAt ?? owner.timestamp, owner.timestamp)
            kept += group.filter { frame in
                !away.contains {
                    $0.start <= frame.capturedAt && $0.end >= min(seen, frame.capturedAt)
                }
            }
        }
        return kept
    }

    private static func uncovered(_ frames: [FrameRecord], in stretch: TimelineStretch)
        -> [FrameRecord]
    {
        let spans = stretch.periods.filter(isScreen).map { period in
            let shownUntil =
                period.isInstant
                ? period.start.addingTimeInterval(TimelineStretch.instantDwell) : period.end
            return (start: period.start, end: shownUntil)
        }.sorted { $0.start < $1.start }
        var next = 0
        var reach = Date.distantPast
        return frames.sorted { $0.capturedAt < $1.capturedAt }.filter { frame in
            while next < spans.count, spans[next].start <= frame.capturedAt {
                reach = max(reach, spans[next].end)
                next += 1
            }
            return reach <= frame.capturedAt
        }
    }

    private static func showing(in stretch: TimelineStretch, at time: Date) -> TimelinePeriod? {
        stretch.periods.last { period in
            guard isScreen(period) else { return false }
            let shownUntil =
                period.isInstant
                ? period.start.addingTimeInterval(TimelineStretch.instantDwell) : period.end
            let atEnd = time == stretch.end && period.end == stretch.end && !period.isInstant
            return period.start <= time && (time < shownUntil || atEnd)
        }
    }

    static func frame(
        _ candidates: [TimelineFrame],
        at time: Date,
        in stretch: TimelineStretch,
        holdingText: Bool
    ) -> TimelineFrame? {
        func fresh(_ frame: TimelineFrame) -> Bool {
            guard let until = frame.until, time < until else { return false }
            return time.timeIntervalSince(frame.record.capturedAt) < TimelineStretch.instantDwell
        }
        guard let current = Self.showing(in: stretch, at: time) else {
            guard let last = candidates.last(where: { $0.record.capturedAt <= time }),
                last.record.capturedAt >= stretch.start, fresh(last),
                Self.showing(in: stretch, at: last.record.capturedAt) == nil,
                !stretch.periods.contains(where: {
                    isScreen($0) && $0.start > last.record.capturedAt && $0.start <= time
                })
            else { return nil }
            return last
        }
        guard case .screen(let id) = current.source else { return nil }
        let own = candidates.filter { $0.momentID == id }
        let past = own.last { $0.record.capturedAt <= time }
        guard holdingText else { return past.flatMap { fresh($0) ? $0 : nil } }
        if let past { return past }
        return own.first {
            $0.record.capturedAt.timeIntervalSince(time) <= PendingMediaRows.momentLinkAllowance
        }
    }

    func showsScreen(in stretch: Int) -> Bool {
        guard selection.stretches.indices.contains(stretch) else { return false }
        return selection.stretches[stretch].periods.contains {
            if case .screen = $0.source { true } else { false }
        }
    }

    func line(at place: TimelinePlace) -> TimelineSource? {
        guard selection.stretches.indices.contains(place.stretch) else { return nil }
        let periods = selection.stretches[place.stretch].periods
        let started = periods.filter { $0.start <= place.time }
        let current = started.last { $0.contains(place.time) } ?? started.max { $0.end < $1.end }
        return (current ?? periods.first)?.source
    }
}
