import Foundation
import RecallCore
import RecallStorage

struct EarlySaveTiming: Sendable {
    var settle: TimeInterval = PendingMediaRows.momentLinkAllowance + 1
    var spacing: TimeInterval = 10
    var holdChecks: [TimeInterval] = [2, 5, HeldFrames.longestHold]
    var wait: @Sendable (TimeInterval) async -> Void = {
        try? await Task.sleep(for: .seconds($0))
    }

    var holdWindow: TimeInterval { holdChecks.max() ?? 0 }
}

struct EarlyCut: Sendable {
    var asked: Date
    var frames: [ClosedRange<Date>]
    var carried: [ClosedRange<Date>] = []

    var watched: [ClosedRange<Date>] { frames + carried }
}

struct SettlingSegment {
    let segment: OpenSegment
    var end: Date?
}

extension FrameRecorder {
    public func saveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> Task<Void, Never>? {
        await askToSaveBuffered(capturedIn: ranges).save
    }

    public func askToSaveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> EarlySaveAnswer {
        let none = EarlySaveAnswer(save: nil)
        guard capturing, videoGap.hold == nil, state.recordsScreenPixels, !isAway() else {
            return none
        }
        let asked = now()
        let frames = ranges.filter { $0.lowerBound <= asked }.map {
            $0.lowerBound...min($0.upperBound, asked)
        }
        let open = openSegments.filter { $0.value.holdsFrames(in: frames) }
        let held = asked.addingTimeInterval(-earlySaveTiming.holdWindow)...asked
        guard !open.isEmpty || frames.contains(where: { $0.overlaps(held) }) else { return none }
        if let last = lastEarlySave {
            let since = asked.timeIntervalSince(last)
            if since >= 0, since < earlySaveTiming.spacing {
                let watched = earlyCut?.watched ?? []
                let unwatched = frames.contains { range in
                    range.overlaps(held)
                        && !watched.contains {
                            $0.lowerBound <= range.lowerBound && range.upperBound <= $0.upperBound
                        }
                }
                let newer = !open.isEmpty || unwatched || frames.contains { $0.upperBound > last }
                let retry = EarlySaveRetry(
                    at: last.addingTimeInterval(earlySaveTiming.spacing),
                    ranges: frames
                )
                return EarlySaveAnswer(save: lastEarlySaveTask, retry: newer ? retry : nil)
            }
        }
        lastEarlySave = asked
        lastEarlySaveTask = nil
        earlyCut = EarlyCut(asked: asked, frames: frames, carried: earlyCut?.frames ?? [])
        earlyCutEnd?.cancel()
        earlyCutEnd = Task { [weak self, timing = earlySaveTiming] in
            var waited: TimeInterval = 0
            for check in timing.holdChecks.sorted() {
                await timing.wait(check - waited)
                waited = check
                guard !Task.isCancelled else { return }
                await self?.saveLate(asked: asked)
            }
            await self?.endEarlyCut(asked: asked)
        }
        guard !open.isEmpty else { return none }
        let save = detachAndSave(open)
        lastEarlySaveTask = save
        return EarlySaveAnswer(save: save)
    }

    func cutsEarly(_ frame: ScreenFrame, after open: OpenSegment) -> Bool {
        guard let cut = earlyCut, frame.capturedAt > cut.asked else { return false }
        return open.holdsFrames(in: cut.watched)
    }

    @discardableResult
    func saveEarly(_ segments: [OpenSegment], endingAt end: Date?) -> Task<Void, Never> {
        settling += segments.map { SettlingSegment(segment: $0, end: end) }
        let id = UUID()
        let save = Task {
            await self.settleAndSave(segments)
            self.earlySaves[id] = nil
        }
        earlySaves[id] = save
        return save
    }

    func saveLongVideos() {
        guard capturing, videoGap.hold == nil, state.recordsScreenPixels, !isAway() else { return }
        let cleared = now().addingTimeInterval(-HeldFrames.longestHold)
        let long = openSegments.values.filter { open in
            open.ownWindow == nil && !open.frames.isEmpty
                && cleared.timeIntervalSince(open.startedAt) >= segmentDuration
        }
        guard !long.isEmpty else { return }
        for open in long { openSegments[open.displayID] = nil }
        saveEarly(long, endingAt: cleared)
    }

    func settlingEnds(displayID: UInt32, at start: Date) {
        for index in settling.indices
        where settling[index].segment.displayID == displayID && settling[index].end == nil {
            settling[index].end = start
        }
    }

    func finishEarlySaves() async {
        forgetEarlyCut()
        await saveSettling()
        let running = Array(earlySaves.values)
        for save in running {
            save.cancel()
        }
        for save in running {
            await save.value
        }
    }

    func discardEarlySaves() {
        forgetEarlyCut()
        for entry in settling {
            entry.segment.cancel()
        }
        settling = []
        for save in earlySaves.values {
            save.cancel()
        }
    }

    private func detachAndSave(_ open: [UInt32: OpenSegment]) -> Task<Void, Never> {
        for displayID in open.keys {
            openSegments[displayID] = nil
        }
        return saveEarly(Array(open.values), endingAt: nil)
    }

    private func forgetEarlyCut() {
        earlyCut = nil
        earlyCutEnd?.cancel()
        earlyCutEnd = nil
    }

    private func saveLate(asked: Date) {
        guard let cut = earlyCut, cut.asked == asked else { return }
        let late = openSegments.filter { $0.value.holdsFrames(in: cut.watched) }
        guard !late.isEmpty else { return }
        _ = detachAndSave(late)
    }

    private func endEarlyCut(asked: Date) {
        guard earlyCut?.asked == asked else { return }
        forgetEarlyCut()
    }

    private func settleAndSave(_ segments: [OpenSegment]) async {
        while segments.contains(where: {
            appending.contains(ObjectIdentifier($0)) && !$0.isCancelled
        }) {
            try? await Task.sleep(for: .milliseconds(2))
            await Task.yield()
        }
        if let newest = segments.compactMap({ $0.frames.last?.capturedAt }).max() {
            let wait = newest.addingTimeInterval(earlySaveTiming.settle).timeIntervalSince(now())
            if wait > 0 { await earlySaveTiming.wait(min(wait, earlySaveTiming.settle)) }
        }
        await saveSettling(segments, holdsQueue: false)
        await savesFinished()
    }

    private func saveSettling(_ wanted: [OpenSegment]? = nil, holdsQueue: Bool = true) async {
        let ready = settling.filter { entry in
            wanted?.contains { $0 === entry.segment } ?? true
        }
        settling.removeAll { entry in ready.contains { $0.segment === entry.segment } }
        let discardsBefore = discardCount
        for entry in ready {
            guard discardCount == discardsBefore else {
                entry.segment.cancel()
                continue
            }
            await save(
                entry.segment,
                endingAt: entry.end ?? earlyEnd(of: entry.segment),
                holdsQueue: holdsQueue
            )
        }
    }

    private func earlyEnd(of segment: OpenSegment) -> Date {
        let last = segment.frames.last?.capturedAt ?? segment.startedAt
        return min(now(), last.addingTimeInterval(keeper.shortestGap))
    }
}
