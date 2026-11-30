import Foundation
import RecallCore
import RecallStorage

/// Keeps the screen's pixels next to the text: the visual record.
///
/// It runs a `FrameSource` (ScreenCaptureKit in the app) while
/// `RecordingState.recordsScreenPixels` is true and the visual record is on
/// in `config.json`. Each frame goes through `FrameRecorder+Frames.swift`:
/// change check, privacy check, HEVC encoder. Every five minutes, and at
/// stop, the segment is encrypted and saved with its rows.
///
/// - Pause stops the stream and throws away the open segment.
/// - Locking the screen, turning the visual record off (text-only mode)
///   and quitting stop the stream and save the open segment.
public actor FrameRecorder: CaptureSource {
    public nonisolated let name = "Visual record"

    /// How long one video file is.
    public static let defaultSegmentDuration: TimeInterval = 300
    /// A hidden setting for testing: `RECALL_VIDEO_SEGMENT_SECONDS=30` makes
    /// the app save a segment every 30 seconds, so a test run does not wait
    /// five minutes. It accepts 10 to 300 seconds and is not in config.json.
    public static let segmentSecondsKey = "RECALL_VIDEO_SEGMENT_SECONDS"

    /// The segment length for these environment variables.
    public static func segmentDuration(environment: [String: String]) -> TimeInterval {
        guard let text = environment[segmentSecondsKey], let seconds = TimeInterval(text),
            (10...defaultSegmentDuration).contains(seconds)
        else { return defaultSegmentDuration }
        return seconds
    }

    let context: CaptureContext
    let source: any FrameSource
    let frontWindow: any FrontWindowCheck
    let saver: SegmentSaver
    let segmentDuration: TimeInterval
    let now: @Sendable () -> Date
    let makeEncoder: MakeVideoEncoder

    var keeper: FrameKeeper
    var openSegments: [UInt32: OpenSegment] = [:]
    var counts = FrameCounts()
    var problem: String?
    /// Frames captured at or before this time were in memory when a delete
    /// asked to drop them, so they are never saved.
    var discardedUntil = Date.distantPast
    /// Goes up each time open segments are thrown away. A save or an append
    /// that was waiting when it changed belongs to what was thrown away.
    var discardCount = 0

    private var state = RecordingState()
    private var started = false
    private var capturing = false
    private var continuation: AsyncStream<ScreenFrame>.Continuation?
    private var consumer: Task<Void, Never>?
    private var lastChange: Task<Void, Never>?

    /// The app's recorder: ScreenCaptureKit, checked against the front
    /// window through Accessibility.
    public init(context: CaptureContext) {
        self.init(
            context: context,
            source: ScreenCaptureFrameSource(),
            frontWindow: AccessibilityFrontWindowCheck(exclusions: context.config.exclusions),
            segmentDuration: Self.segmentDuration(environment: ProcessInfo.processInfo.environment)
        )
    }

    /// Tests and the spike pass their own source, front window check and
    /// clock.
    public init(
        context: CaptureContext,
        source: any FrameSource,
        frontWindow: any FrontWindowCheck,
        segmentDuration: TimeInterval = defaultSegmentDuration,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            context: context,
            source: source,
            frontWindow: frontWindow,
            segmentDuration: segmentDuration,
            now: now,
            makeEncoder: makeHEVCEncoder
        )
    }

    /// Tests also pass a fake encoder, so they encode no video.
    init(
        context: CaptureContext,
        source: any FrameSource,
        frontWindow: any FrontWindowCheck,
        segmentDuration: TimeInterval,
        now: @escaping @Sendable () -> Date,
        makeEncoder: @escaping MakeVideoEncoder
    ) {
        self.makeEncoder = makeEncoder
        self.context = context
        self.source = source
        self.frontWindow = frontWindow
        self.saver = SegmentSaver(database: context.database, mediaFiles: context.mediaFiles)
        self.segmentDuration = segmentDuration
        self.now = now
        self.keeper = FrameKeeper(maxFramesPerSecond: context.visualRecord.maxFramesPerSecond)
    }

    public func start() async throws {
        started = true
        await followState()
    }

    public func stop() async {
        started = false
        await followState()
    }

    public func apply(_ state: RecordingState) async {
        self.state = state
        await followState()
    }

    public func statusLine() async -> String {
        if !context.visualRecord.enabled || !state.visualRecordEnabled {
            return "off (text only)"
        }
        if state.paused {
            return "paused"
        }
        if state.isAway {
            return "paused while away"
        }
        if let problem {
            return problem
        }
        guard capturing else { return "stopped" }
        return "recording, \(counts.kept) frames kept, \(counts.segmentsSaved) segments saved"
    }

    /// Throws away the open segments, which live only in memory, and keeps
    /// capturing into new ones. "Delete the last N minutes" calls it.
    /// Frames captured before now that are still on their way are dropped
    /// too, so none of the deleted minutes can be saved a moment later.
    public func discardBuffered() async {
        discardedUntil = max(discardedUntil, now())
        discardOpenSegments()
        keeper.reset()
    }

    /// What the recorder has done since launch. The spike reads this.
    public func frameCounts() -> FrameCounts {
        counts
    }

    /// Starts or stops capture to match the switches.
    ///
    /// Switch changes can arrive while an earlier start or stop is still
    /// waiting on ScreenCaptureKit, so each change waits for the one before.
    private func followState() async {
        let previous = lastChange
        let change = Task {
            await previous?.value
            await self.startOrStopCapture()
        }
        lastChange = change
        await change.value
    }

    private func startOrStopCapture() async {
        let wanted = started && context.visualRecord.enabled && state.recordsScreenPixels
        if wanted && !capturing {
            await startCapture()
        } else if !wanted && capturing {
            // Pause throws the open segment away; locking the screen,
            // text-only mode and quit save it.
            await stopCapture(keepOpenSegments: !state.paused)
        } else if state.paused {
            discardOpenSegments()
        }
    }

    private func startCapture() async {
        keeper.reset()
        let (frames, continuation) = AsyncStream.makeStream(
            of: ScreenFrame.self,
            // If saving falls behind, drop old frames instead of holding
            // ScreenCaptureKit's buffers.
            bufferingPolicy: .bufferingNewest(2)
        )
        let settings = FrameSourceSettings(
            resolutionScale: context.visualRecord.resolutionScale,
            maxFramesPerSecond: context.visualRecord.maxFramesPerSecond,
            exclusions: context.config.exclusions
        )
        do {
            try await source.start(settings: settings) { continuation.yield($0) }
        } catch {
            problem = "\(error)"
            continuation.finish()
            return
        }
        problem = nil
        capturing = true
        self.continuation = continuation
        consumer = Task {
            for await frame in frames {
                await self.handle(frame)
            }
        }
    }

    private func stopCapture(keepOpenSegments: Bool) async {
        capturing = false
        await source.stop()
        continuation?.finish()
        continuation = nil
        await consumer?.value
        consumer = nil
        if keepOpenSegments {
            await saveOpenSegments(endingAt: now())
        } else {
            discardOpenSegments()
        }
    }

    /// Deletes video segments that ended before `cutoff`, rows and files.
    /// The retention job calls it with now minus `context.retention.videoDays`.
    @discardableResult
    public func purgeVideo(olderThan cutoff: Date) throws -> [VideoSegment] {
        try VideoRetention(
            database: context.database,
            mediaFolder: MediaFolder(
                dataDirectory: context.dataDirectory
            )
        ).purgeVideo(olderThan: cutoff)
    }
}
