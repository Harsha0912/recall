import Foundation

extension FrameRecorder {
    /// One frame from the source, in order: change check, privacy check,
    /// then into the display's open segment.
    func handle(_ frame: ScreenFrame) async {
        counts.seen += 1
        guard let thumbnail = LumaThumbnail(pixelBuffer: frame.pixelBuffer) else {
            problem = "unexpected pixel format"
            return
        }
        guard keeper.shouldKeep(thumbnail, displayID: frame.displayID, at: frame.capturedAt)
        else {
            return
        }
        // Asked only for frames we would keep, because it reads the front
        // window through Accessibility.
        if frontWindow.blockingReason() != nil {
            counts.droppedForPrivacy += 1
            return
        }
        do {
            guard try await append(frame) else { return }
            keeper.markKept(thumbnail, displayID: frame.displayID, at: frame.capturedAt)
            counts.kept += 1
        } catch {
            problem = "could not encode a frame: \(error)"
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
        }
        let segment = try openSegments[frame.displayID] ?? OpenSegment(startingWith: frame)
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

    /// Throws away every open segment without saving it.
    func discardOpenSegments() {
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
        do {
            let closed = try await segment.finish(at: end)
            let saved = try saver.save(closed)
            counts.segmentsSaved += 1
            counts.bytesWritten += saved.bytes
        } catch {
            problem = "could not save video: \(error)"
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

    public init() {}
}
