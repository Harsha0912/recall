import Foundation
import RecallStorage

extension FrameRecorder {
    func handle(_ checked: CheckedFrame) async {
        let frame = checked.frame
        counts.seen += 1
        if let discardedUntil, frame.heldAt <= discardedUntil { return }
        if checked.capturedWhileAway || isAway() {
            keeper.forgetThumbnail(displayID: frame.displayID)
            recentFrames?.forget(displayID: frame.displayID)
            counts.droppedWhileAway += 1
            ledger.dropped(.away)
            return
        }
        if let reason = checked.blockedBy {
            keeper.forgetThumbnail(displayID: frame.displayID)
            recentFrames?.forget(displayID: frame.displayID)
            counts.droppedForPrivacy += 1
            let drop = FrameDrop.front(reason)
            ledger.dropped(drop)
            privacySkip.blocked(app: checked.blockedApp, at: frame.capturedAt, drop: drop)
            return
        }
        privacySkip.allowed()
        guard let thumbnail = LumaThumbnail(pixelBuffer: frame.pixelBuffer) else {
            lastFailure = "unexpected pixel format"
            return
        }
        let changed = keeper.changedFraction(thumbnail, displayID: frame.displayID)
        guard keeper.shouldKeep(changed: changed, displayID: frame.displayID, at: frame.capturedAt)
        else {
            counts.countSkipped(changed)
            return
        }
        let discardsBefore = discardCount
        let previous = keeper.lastKeptAt(displayID: frame.displayID)
        do {
            guard try await append(frame), discardCount == discardsBefore else { return }
            keeper.markKept(thumbnail, displayID: frame.displayID, at: frame.capturedAt)
            if capturing && !isAway() { recentFrames?.keep(frame) }
            counts.kept += 1
            if keeper.steady { counts.countSteady(frame, changed: changed, after: previous) }
            failuresInARow = 0
        } catch {
            lastFailure = "could not encode a frame: \(error)"
        }
    }

    private func append(_ frame: ScreenFrame) async throws -> Bool {
        if let open = openSegments[frame.displayID] {
            if !open.accepts(frame, maxDuration: segmentDuration) {
                openSegments[frame.displayID] = nil
                await save(open, endingAt: frame.capturedAt)
                if let discardedUntil, frame.heldAt <= discardedUntil { return false }
            } else if cutsEarly(frame, after: open) {
                openSegments[frame.displayID] = nil
                saveEarly([open], endingAt: frame.capturedAt)
            }
        }
        if openSegments[frame.displayID] == nil {
            settlingEnds(displayID: frame.displayID, at: frame.capturedAt)
        }
        let segment =
            try openSegments[frame.displayID]
            ?? OpenSegment(startingWith: frame, makeEncoder: makeEncoder)
        openSegments[frame.displayID] = segment
        appending.insert(ObjectIdentifier(segment))
        defer { appending.remove(ObjectIdentifier(segment)) }
        return try await segment.append(frame)
    }

    func saveOpenSegments(endingAt end: Date) async {
        let discardsBefore = discardCount
        await finishEarlySaves()
        let segments = openSegments.values
        openSegments = [:]
        for segment in segments {
            guard discardCount == discardsBefore else {
                segment.cancel()
                continue
            }
            await save(segment, endingAt: end)
        }
        await savesFinished()
    }

    func steadyLine() async -> String? {
        guard keeper.steady, capturing, let source = await source.steadyCounts() else {
            return nil
        }
        let gap = counts.longestKeptGap.formatted(.number.precision(.fractionLength(1)))
        return source.line
            + ", kept \(counts.kept) (\(counts.keptUnchanged) unchanged, "
            + "\(counts.keptFromSnapshots) filled), longest kept gap \(gap) s"
    }

    func savesFinished() async {
        await saving?.value
    }

    func discardOpenSegments() {
        discardCount += 1
        for segment in openSegments.values {
            segment.cancel()
        }
        openSegments = [:]
        discardEarlySaves()
    }

    func save(_ segment: OpenSegment, endingAt end: Date) async {
        guard !segment.frames.isEmpty else {
            segment.cancel()
            return
        }
        let discardsBefore = discardCount
        do {
            let closed = try await segment.finish(at: end)
            guard discardCount == discardsBefore else { return }
            queueSave(closed)
        } catch is CancellationError {
            return
        } catch {
            lastFailure = "could not save video: \(error)"
        }
    }

    private func queueSave(_ closed: ClosedSegment) {
        let previous = saving
        let saver = saver
        let queue = saveQueue
        saving = Task {
            await previous?.value
            let result: Result<VideoSegment, any Error> = await withCheckedContinuation {
                continuation in
                queue.async { continuation.resume(returning: Result { try saver.save(closed) }) }
            }
            finishSave(result)
        }
    }

    private func finishSave(_ result: Result<VideoSegment, any Error>) {
        switch result {
        case .success(let saved):
            lastFailure = nil
            counts.segmentsSaved += 1
            counts.bytesWritten += saved.bytes
        case .failure(let error):
            lastFailure = "could not save video: \(error)"
        }
    }
}

public struct FrameCounts: Equatable, Sendable {
    public var seen = 0
    public var kept = 0
    public var droppedForPrivacy = 0
    public var droppedWhileAway = 0
    public var segmentsSaved = 0
    public var bytesWritten = 0
    public var skippedUnchanged = 0
    public var skippedTinyChange = 0
    public var skippedSmallChange = 0
    public var keptUnchanged = 0
    public var keptFromSnapshots = 0
    public var longestKeptGap: TimeInterval = 0

    public init() {}

    mutating func countSteady(_ frame: ScreenFrame, changed: Double?, after previous: Date?) {
        if changed == 0 { keptUnchanged += 1 }
        if frame.origin == .snapshot { keptFromSnapshots += 1 }
        if let previous {
            longestKeptGap = max(longestKeptGap, frame.capturedAt.timeIntervalSince(previous))
        }
    }

    mutating func countSkipped(_ changedFraction: Double?) {
        guard let changedFraction else { return }
        if changedFraction == 0 {
            skippedUnchanged += 1
        } else if changedFraction < 0.000_2 {
            skippedTinyChange += 1
        } else if changedFraction < FrameKeeper.defaultMinChangedFraction {
            skippedSmallChange += 1
        }
    }
}
