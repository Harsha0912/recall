import Foundation
import RecallCore
import RecallKit
import RecallStorage

struct TimelineGone: Equatable, Sendable {
    var sources: Set<TimelineSource> = []
    var screens: Set<UUID> = []
    var frame = false
    var sound = false

    var isEmpty: Bool { sources.isEmpty && screens.isEmpty && !frame && !sound }

    func covers(_ time: Date, in selection: TimelineSelection) -> Bool {
        selection.periods.contains { sources.contains($0.source) && $0.contains(time) }
    }
}

extension TimelineEvidence {
    private var sideScreens: [TimelinePeriod] { spoken.values.flatMap(\.periods) }

    func holds(_ gone: TimelineGone) -> Bool {
        selection.periods.contains { gone.sources.contains($0.source) && !$0.isEmptied }
            || frames.joined().contains { gone.screens.contains($0.momentID) }
    }

    @concurrent
    func gone(
        showing frame: FrameRecord?,
        sounding: Set<TimelineSource>,
        database: RecallDatabase
    ) async throws -> TimelineGone {
        try Task.checkCancellation()
        let periods = selection.periods
        var screens = Set(frames.joined().map(\.momentID))
        var transcripts: [Int64] = []
        for period in periods + sideScreens {
            switch period.source {
            case .screen(let id): screens.insert(id)
            case .speech(_, let id): transcripts.append(id)
            }
        }
        let present = try database.present(moments: Array(screens), transcripts: transcripts)
        var gone = TimelineGone(
            sources: Set(
                (periods + sideScreens).filter { !present.has($0.item.source) }.map(\.source)
            ),
            screens: screens.filter { !present.has($0, wasEmptied: true) }
        )
        if let frame {
            gone.frame = try frame.id.map { try database.video.frame(id: $0) != frame } ?? true
        }
        for source in sounding {
            guard let segment = speech[source]?.segment, let id = segment.id else { continue }
            if try database.audioSegments.segment(id: id) != segment { gone.sound = true }
        }
        return gone
    }

    @concurrent
    func remaining(
        of items: [SearchItem],
        without gone: TimelineGone,
        briefly: Bool,
        database: RecallDatabase
    ) async throws -> [SearchItem] {
        let shown = Set(selection.periods.map(\.source))
        var noted = Set(unavailable.filter { $0.reason == .deleted }.map(\.track))
        return try items.compactMap { item in
            guard let source = TimelinePeriod(item)?.source, shown.contains(source) else {
                return item.withoutContent
            }
            if gone.sources.contains(source) {
                return noted.insert(source.track).inserted || !briefly ? item.withoutContent : nil
            }
            guard let saved = try Self.stored(item.source, database: database),
                Self.isSame(saved, as: item.source)
            else { return item }
            var item = item
            item.source = saved
            return item
        }
    }
}

extension TimelinePeriod {
    fileprivate var isEmptied: Bool {
        guard case .screen(let moment) = item.source else { return false }
        return moment.isEmptied
    }
}

extension SearchItem {
    fileprivate var withoutContent: SearchItem {
        var item = self
        item.snippet = ""
        switch source {
        case .screen(var moment):
            moment.text = ""
            moment.windowTitle = ""
            moment.url = nil
            item.source = .screen(moment)
        case .audio(var record):
            record.text = ""
            record.speaker = nil
            item.source = .audio(record)
        }
        return item
    }
}

extension TimelineSelection {
    func landing(from old: TimelineSelection, at offset: TimeInterval) -> (
        offset: TimeInterval, inside: Bool
    ) {
        guard let place = old.place(at: offset) else { return (0, false) }
        let before = old.stretches[place.stretch]
        if let same = stretches.firstIndex(where: {
            $0.start == before.start && $0.end == before.end
        }) {
            let local = min(max(offset, 0), old.length) - old.starts[place.stretch]
            return (starts[same] + min(local, stretches[same].length), true)
        }
        if let index = stretches.firstIndex(where: {
            $0.start <= place.time && place.time <= $0.end
        }), let found = self.offset(of: place.time, in: index) {
            return (found, true)
        }
        let next = stretches.firstIndex { $0.start > place.time }
        return (next.map { starts[$0] } ?? length, false)
    }
}
