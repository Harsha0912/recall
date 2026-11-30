import Foundation

extension FrameRecorder {
    /// One frame from the source, in order: change check, privacy check,
    /// then into the display's open segment.
    func handle(_ frame: ScreenFrame) async {
        counts.seen += 1
        guard frame.capturedAt > discardedUntil else { return }
        guard let thumbnail = LumaThumbnail(pixelBuffer: frame.pixelBuffer) else {
            lastFailure = "unexpected pixel format"
            return
        }
        guard keeper.shouldKeep(thumbnail, displayID: frame.displayID, at: frame.capturedAt)
        else {
            counts.countSkipped(keeper.changedFraction(thumbnail, displayID: frame.displayID))
            return
        }
        // Asked only for frames we would keep, because it reads the front
        // window through Accessibility.
        if frontWindow.blockingReason() != nil {
            counts.droppedForPrivacy += 1
            return
        }
        let discardsBefore = discardCount
        do {
            guard try await append(frame), discardCount == discardsBefore else { return }
            keeper.markKept(thumbnail, displayID: frame.displayID, at: frame.capturedAt)
            counts.kept += 1
            failuresInARow = 0
        } catch {
            lastFailure = "could not encode a frame: \(error)"
        }
    }

    /// Adds `frame` to its display's open segment, first closing that
    /// segment when the frame does not fit (too late or a new size).
    private func append(_ frame: ScreenFrame) async throws -> Bool {
        if let open = openSegments[frame.displayID],
            !open.accepts(frame, maxDuration: segmentDuration)
        {
            openSegments[frame.displayID] = nil
            await save(open, endingAt: frame.capturedAt)
            // A delete may have come while that segment was saved.
            guard frame.capturedAt > discardedUntil else { return false }
        }
        let segment =
            try openSegments[frame.displayID]
            ?? OpenSegment(startingWith: frame, makeEncoder: makeEncoder)
        openSegments[frame.displayID] = segment
        return try await segment.append(frame)
    }

    /// Finishes, encrypts and saves every open segment.
    func saveOpenSegments(endingAt end: Date) async {
        let segments = openSegments.values
        openSegments = [:]
        for segment in segments {
            await save(segment, endingAt: end)
        }
    }

    /// Throws away every open segment without saving it, and any segment
    /// that is being finished right now.
    func discardOpenSegments() {
        discardCount += 1
        for segment in openSegments.values {
            segment.cancel()
        }
        openSegments = [:]
    }

    private func save(_ segment: OpenSegment, endingAt end: Date) async {
        guard !segment.frames.isEmpty else {
            segment.cancel()
            return
        }
        let discardsBefore = discardCount
        do {
            let closed = try await segment.finish(at: end)
            // Thrown away while it was being finished: never save it.
            guard discardCount == discardsBefore else { return }
            let saved = try saver.save(closed)
            // A save that works clears an earlier save or encode failure.
            lastFailure = nil
            counts.segmentsSaved += 1
            counts.bytesWritten += saved.bytes
        } catch is CancellationError {
            return
        } catch {
            lastFailure = "could not save video: \(error)"
        }
    }
}

/// What the visual record did since launch.
public struct FrameCounts: Equatable, Sendable {
    /// Frames the source delivered.
    public var seen = 0
    /// Frames that went into a video segment.
    public var kept = 0
    /// Frames that changed enough but were dropped because a private
    /// window or blocked site was in front.
    public var droppedForPrivacy = 0
    public var segmentsSaved = 0
    /// Encrypted bytes written to the media folder.
    public var bytesWritten = 0
    /// Skipped frames, by how much of the picture changed: not at all,
    /// under 0.02% (a cursor or a clock), or under the keep threshold.
    /// They show whether the threshold is right without looking at pixels.
    public var skippedUnchanged = 0
    public var skippedTinyChange = 0
    public var skippedSmallChange = 0

    public init() {}

    /// Counts one frame `FrameKeeper` skipped, by how much it changed. A
    /// frame skipped for the frame rate cap lands here too.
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
