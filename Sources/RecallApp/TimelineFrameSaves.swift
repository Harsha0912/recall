import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage

enum TimelineFrameRanges {
    static func ranges(
        of items: [SearchItem],
        nextMoment: (Date) throws -> Date?
    ) rethrows -> [ClosedRange<Date>] {
        let allowance = SegmentSaver.momentLinkAllowance
        return try items.compactMap { item -> ClosedRange<Date>? in
            guard case .screen(let moment) = item.source else { return nil }
            let lower = moment.timestamp.addingTimeInterval(-allowance)
            var upper = (moment.updatedAt ?? moment.timestamp)
                .addingTimeInterval(MomentStore.onScreenLimit - allowance)
            if let next = try nextMoment(moment.timestamp) {
                upper = min(upper, next.addingTimeInterval(-allowance - 0.001))
            }
            return upper >= lower ? lower...upper : nil
        }
    }

    @concurrent
    static func load(_ items: [SearchItem], database: RecallDatabase) async -> [ClosedRange<Date>] {
        (try? ranges(of: items) { try database.moments.nextTimestamp(after: $0) }) ?? []
    }
}

@MainActor
final class TimelineFrameSaves {
    typealias Ranges = @Sendable ([SearchItem]) async -> [ClosedRange<Date>]
    typealias Save =
        @Sendable ([ClosedRange<Date>], @escaping @Sendable () async -> Bool) async -> Void

    private var opens = 0

    func timelineOpened(
        _ items: [SearchItem],
        ranges: @escaping Ranges,
        isShowing: @escaping @MainActor () -> Bool,
        save: @escaping Save
    ) {
        opens += 1
        let mine = opens
        Task {
            let wanted = await ranges(items)
            guard !wanted.isEmpty, self.opens == mine, isShowing() else { return }
            await save(wanted) { [weak self] in
                guard let self else { return false }
                return await MainActor.run { self.opens == mine && isShowing() }
            }
        }
    }
}

extension AppDelegate {
    func saveFramesWhenTimelineOpens() {
        let base = searchPanel.actions
        searchPanel.actions = { [weak self] model in
            var actions = base(model)
            guard let show = actions.viewTimeline else { return actions }
            actions.viewTimeline = { [weak self, weak model] selected in
                show(selected)
                guard let self, let sources = self.sources else { return }
                let database = selected.context.database
                self.timelineFrames.timelineOpened(
                    selected.items,
                    ranges: { await TimelineFrameRanges.load($0, database: database) },
                    isShowing: { [weak self, weak model] in
                        guard let self, !self.controller.state.control.paused else {
                            return false
                        }
                        return model?.timeline?.items == selected.items && selected.canAccess()
                    },
                    save: { ranges, isWanted in
                        await sources.saveBuffered(capturedIn: ranges, isWanted: isWanted)
                    }
                )
            }
            return actions
        }
    }
}
