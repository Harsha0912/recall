import Foundation
import RecallCore
import RecallKit
import RecallStorage

enum TimelineTrack: Int, CaseIterable, Sendable {
    case screen
    case microphone
    case system

    var name: String {
        switch self {
        case .screen: "Screen"
        case .microphone: "Microphone"
        case .system: "System audio"
        }
    }

    var symbol: String {
        switch self {
        case .screen: "display"
        case .microphone: "mic.fill"
        case .system: "speaker.wave.2.fill"
        }
    }
}

enum TimelineSource: Hashable, Sendable {
    case screen(UUID)
    case speech(AudioStream, Int64)

    var track: TimelineTrack {
        switch self {
        case .screen: .screen
        case .speech(.mic, _): .microphone
        case .speech(.system, _): .system
        }
    }
}

struct TimelinePeriod: Equatable, Sendable, Identifiable {
    let source: TimelineSource
    let item: SearchItem
    let start: Date
    let end: Date

    var id: TimelineSource { source }
    var isInstant: Bool { end == start }

    init?(_ item: SearchItem) {
        switch item.source {
        case .screen(let moment):
            source = .screen(moment.id)
            start = moment.timestamp
            end = max(moment.updatedAt ?? moment.timestamp, moment.timestamp)
        case .audio(let record):
            guard let id = record.id, record.endedAt > record.startedAt else { return nil }
            source = .speech(record.stream, id)
            start = record.startedAt
            end = record.endedAt
        }
        self.item = item
    }

    private init(source: TimelineSource, item: SearchItem, start: Date, end: Date) {
        self.source = source
        self.item = item
        self.start = start
        self.end = end
    }

    func contains(_ time: Date) -> Bool {
        isInstant ? time == start : start <= time && time < end
    }

    func clipped(to window: RecentReplayWindow) -> TimelinePeriod? {
        if isInstant { return start >= window.start && start < window.end ? self : nil }
        let lower = max(start, window.start)
        let upper = min(end, window.end)
        guard lower < upper else { return nil }
        return TimelinePeriod(source: source, item: item, start: lower, end: upper)
    }
}

struct TimelineStretch: Equatable, Sendable {
    static let instantDwell: TimeInterval = 2

    let start: Date
    let end: Date
    let periods: [TimelinePeriod]
    var bounded = false

    var duration: TimeInterval { end.timeIntervalSince(start) }
    var length: TimeInterval { duration > 0 ? duration : Self.instantDwell }

    func time(at local: TimeInterval) -> Date {
        start.addingTimeInterval(min(max(local, 0), duration))
    }
}

struct TimelinePlace: Equatable, Sendable {
    let stretch: Int
    let time: Date
}

struct TimelineSelection: Equatable, Sendable {
    let stretches: [TimelineStretch]
    let starts: [TimeInterval]
    let length: TimeInterval

    static func periods(from items: [SearchItem]) -> (kept: [TimelinePeriod], rejected: Int) {
        var seen = Set<TimelineSource>()
        var kept: [TimelinePeriod] = []
        var rejected = 0
        for item in items {
            guard let period = TimelinePeriod(item) else {
                rejected += 1
                continue
            }
            if seen.insert(period.source).inserted { kept.append(period) }
        }
        return (kept, rejected)
    }

    static func ordered(_ periods: [TimelinePeriod]) -> [TimelinePeriod] {
        periods.enumerated().sorted { a, b in
            if a.element.start != b.element.start { return a.element.start < b.element.start }
            if a.element.isInstant != b.element.isInstant { return b.element.isInstant }
            if a.element.source.track != b.element.source.track {
                return a.element.source.track.rawValue < b.element.source.track.rawValue
            }
            return a.offset < b.offset
        }.map(\.element)
    }

    init(window: RecentReplayWindow, periods: [TimelinePeriod]) {
        var seen = Set<TimelineSource>()
        let kept = Self.ordered(
            periods.filter { seen.insert($0.source).inserted }.compactMap { $0.clipped(to: window) }
        )
        guard !kept.isEmpty else {
            self.stretches = []
            self.starts = []
            self.length = 0
            return
        }
        let stretch = TimelineStretch(
            start: window.start,
            end: window.end,
            periods: kept,
            bounded: true
        )
        self.stretches = [stretch]
        self.starts = [0]
        self.length = stretch.length
    }

    init(periods: [TimelinePeriod]) {
        let ordered = Self.ordered(periods)
        var stretches: [TimelineStretch] = []
        var run: [TimelinePeriod] = []
        var end = Date.distantPast
        for period in ordered {
            let touchingInstant = period.isInstant && period.start == end
            if let first = run.first, period.start > end || (touchingInstant && end > first.start) {
                stretches.append(TimelineStretch(start: first.start, end: end, periods: run))
                run = []
            }
            end = run.isEmpty ? period.end : max(end, period.end)
            run.append(period)
        }
        if let first = run.first {
            stretches.append(TimelineStretch(start: first.start, end: end, periods: run))
        }
        var starts: [TimeInterval] = []
        var total: TimeInterval = 0
        for stretch in stretches {
            starts.append(total)
            total += stretch.length
        }
        self.stretches = stretches
        self.starts = starts
        self.length = total
    }

    var periods: [TimelinePeriod] { stretches.flatMap(\.periods) }

    var window: RecentReplayWindow? {
        guard stretches.count == 1, let only = stretches.first, only.bounded else { return nil }
        return RecentReplayWindow(start: only.start, end: only.end)
    }

    func place(at offset: TimeInterval) -> TimelinePlace? {
        guard !stretches.isEmpty else { return nil }
        let clamped = min(max(offset, 0), length)
        let index = starts.lastIndex { $0 <= clamped } ?? 0
        return TimelinePlace(
            stretch: index,
            time: stretches[index].time(at: clamped - starts[index])
        )
    }

    func offset(of time: Date, in stretch: Int) -> TimeInterval? {
        guard stretches.indices.contains(stretch) else { return nil }
        let local = time.timeIntervalSince(stretches[stretch].start)
        return starts[stretch] + min(max(local, 0), stretches[stretch].duration)
    }

    func offset(of source: TimelineSource) -> TimeInterval? {
        for (index, stretch) in stretches.enumerated() {
            if let period = stretch.periods.first(where: { $0.source == source }) {
                return offset(of: period.start, in: index)
            }
        }
        return nil
    }

    func skipped(before stretch: Int) -> TimeInterval? {
        guard stretch > 0, stretches.indices.contains(stretch) else { return nil }
        return stretches[stretch].start.timeIntervalSince(stretches[stretch - 1].end)
    }
}

struct TimelineLayout: Equatable {
    static let gapWidth: CGFloat = 26
    static let gapShare: CGFloat = 0.4

    let selection: TimelineSelection
    let width: CGFloat

    private var gaps: CGFloat { CGFloat(max(0, selection.stretches.count - 1)) }

    var gap: CGFloat {
        guard gaps > 0, width > 0 else { return 0 }
        return min(Self.gapWidth, width * Self.gapShare / gaps)
    }

    var scale: CGFloat {
        guard selection.length > 0, width > 0 else { return 0 }
        return (width - gaps * gap) / CGFloat(selection.length)
    }

    func origin(of stretch: Int) -> CGFloat {
        CGFloat(selection.starts[stretch]) * scale + CGFloat(stretch) * gap
    }

    func x(offset: TimeInterval) -> CGFloat {
        guard let place = selection.place(at: offset) else { return 0 }
        let local = min(max(offset, 0), selection.length) - selection.starts[place.stretch]
        return origin(of: place.stretch) + CGFloat(local) * scale
    }

    func span(from start: Date, to end: Date, in stretch: Int) -> ClosedRange<CGFloat> {
        let piece = selection.stretches[stretch]
        let origin = origin(of: stretch)
        guard piece.duration > 0 else { return origin...origin + CGFloat(piece.length) * scale }
        let lower = min(max(start.timeIntervalSince(piece.start), 0), piece.duration)
        let upper = min(max(end.timeIntervalSince(piece.start), lower), piece.duration)
        return origin + CGFloat(lower) * scale...origin + CGFloat(upper) * scale
    }

    func offset(x: CGFloat) -> TimeInterval {
        guard scale > 0 else { return 0 }
        for index in selection.stretches.indices.reversed() {
            let origin = origin(of: index)
            if x >= origin || index == 0 {
                let local = TimeInterval((x - origin) / scale)
                return selection.starts[index]
                    + min(max(local, 0), selection.stretches[index].length)
            }
        }
        return 0
    }
}
