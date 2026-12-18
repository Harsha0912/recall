import Foundation
import RecallCore
import RecallKit
import RecallStorage

enum RecentFrameRanges {
    static let longest: TimeInterval = 3_600

    static func ranges(
        for asked: [ClosedRange<Date>],
        now: Date,
        moments: (ClosedRange<Date>) throws -> [Moment],
        before: (Date) throws -> Moment?,
        nextMoment: (Date) throws -> Date?
    ) rethrows -> [ClosedRange<Date>] {
        let floor = now.addingTimeInterval(-longest)
        var found: [ClosedRange<Date>] = []
        for range in asked {
            let lower = max(range.lowerBound, floor)
            let upper = min(range.upperBound, now)
            guard lower <= upper else { continue }
            var shown = try moments(lower...upper)
            if let carried = try before(lower) { shown.insert(carried, at: 0) }
            let items = shown.map {
                SearchItem(source: .screen($0), snippet: "", score: 0, foundBy: [])
            }
            found += try TimelineFrameRanges.ranges(of: items, nextMoment: nextMoment).compactMap {
                let start = max($0.lowerBound, lower)
                let end = min($0.upperBound, upper)
                return start <= end ? start...end : nil
            }
        }
        return TimelineFrameSaves.merged(found)
    }

    @concurrent
    static func load(
        _ asked: [ClosedRange<Date>],
        now: Date,
        database: RecallDatabase
    ) async -> [ClosedRange<Date>] {
        let store = database.moments
        return
            (try? ranges(
                for: asked,
                now: now,
                moments: {
                    try store.moments(from: $0.lowerBound, to: $0.upperBound, withText: false)
                },
                before: { lower in
                    try store.moments(
                        from: lower.addingTimeInterval(-MomentStore.onScreenLimit),
                        to: lower,
                        limit: 1,
                        newestFirst: true,
                        withText: false
                    ).first
                },
                nextMoment: { try store.nextTimestamp(after: $0) }
            )) ?? []
    }
}

extension RecentCapture {
    init?(_ state: MenuState, visualAllowed: Bool) {
        switch state.phase {
        case .paused, .asleep, .away:
            self = .paused
        case .recording:
            if state.control.isStopped {
                self = .paused
            } else if state.control.recordsScreenPixels && visualAllowed {
                self = .recording
            } else {
                self = .screenOff
            }
        case .starting, .needsPermission, .upgrading, .error:
            return nil
        }
    }
}

extension AppDelegate {
    func openRecentReplay() {
        guard !awayGate.isAway, !controller.state.isAway, !controller.state.isAsleep else { return }
        searchPanel.showRecent(search: panelSearch, state: controller.state) {
            [weak self] context in
            self?.canAccess(context) == true
        }
    }

    func wireRecentReplay() {
        searchPanel.recentOpened = { [weak self] model, session in
            session.player.capture = { [weak self] in
                guard let self else { return .screenOff }
                return RecentCapture(
                    self.controller.state,
                    visualAllowed: self.lifecycleCoordinator.visualRecordAllowed
                ) ?? .screenOff
            }
            guard let self, let sources = self.sources, let context = model.search?.context else {
                return
            }
            let database = context.database
            session.player.requestSave = self.timelineFrames.timelineOpened(
                [],
                ranges: { _ in [] },
                isShowing: { [weak self, weak model, weak session] in
                    guard let self, let model, let session,
                        !self.controller.state.control.paused,
                        self.searchPanel.model === model, model.timeline === session
                    else { return false }
                    return self.canAccess(context)
                },
                save: { asked, isWanted in
                    guard await isWanted() else { return }
                    let wanted = await RecentFrameRanges.load(
                        asked,
                        now: Date(),
                        database: database
                    )
                    guard !wanted.isEmpty else { return }
                    await sources.saveBuffered(capturedIn: wanted, isWanted: isWanted)
                }
            )
        }
    }
}
