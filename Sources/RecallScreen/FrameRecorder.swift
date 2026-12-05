import Foundation
import RecallCore
import RecallStorage

public actor FrameRecorder: CaptureSource {
    public nonisolated let name = "Visual record"

    public static let defaultSegmentDuration: TimeInterval = 300
    public static let segmentSecondsKey = "RECALL_VIDEO_SEGMENT_SECONDS"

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
    let recentFrames: RecentFrames?

    var keeper: FrameKeeper
    var openSegments: [UInt32: OpenSegment] = [:]
    var counts = FrameCounts()
    var problem: String?
    var lastFailure: String?
    var discardedUntil = Date.distantPast
    var discardCount = 0
    var privacySkip = PrivacySkip()

    var state = RecordingState()
    var started = false
    var capturing = false
    var continuation: AsyncStream<CheckedFrame>.Continuation?
    var consumer: Task<Void, Never>?
    var lastChange: Task<Void, Never>?
    var captureCount = 0
    var failuresInARow = 0
    var restartTask: Task<Void, Never>?
    let restartTiming: RestartTiming

    public init(context: CaptureContext, recentFrames: RecentFrames? = nil) {
        self.init(
            context: context,
            source: ScreenCaptureFrameSource(),
            frontWindow: AccessibilityFrontWindowCheck(exclusions: context.config.exclusions),
            segmentDuration: Self.segmentDuration(environment: ProcessInfo.processInfo.environment),
            recentFrames: recentFrames
        )
    }

    public init(
        context: CaptureContext,
        source: any FrameSource,
        frontWindow: any FrontWindowCheck,
        segmentDuration: TimeInterval = defaultSegmentDuration,
        now: @escaping @Sendable () -> Date = { Date() },
        recentFrames: RecentFrames? = nil
    ) {
        self.init(
            context: context,
            source: source,
            frontWindow: frontWindow,
            segmentDuration: segmentDuration,
            now: now,
            makeEncoder: makeHEVCEncoder,
            restartTiming: RestartTiming(),
            recentFrames: recentFrames
        )
    }

    init(
        context: CaptureContext,
        source: any FrameSource,
        frontWindow: any FrontWindowCheck,
        segmentDuration: TimeInterval,
        now: @escaping @Sendable () -> Date,
        makeEncoder: @escaping MakeVideoEncoder,
        restartTiming: RestartTiming = RestartTiming(),
        recentFrames: RecentFrames? = nil
    ) {
        self.recentFrames = recentFrames
        self.makeEncoder = makeEncoder
        self.restartTiming = restartTiming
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
        restartTask?.cancel()
        restartTask = nil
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
        var line = "recording, \(counts.kept) frames kept, \(counts.segmentsSaved) segments saved"
        if let skipping = privacySkip.note(now: now()) {
            line += ", \(skipping)"
        }
        guard let lastFailure else { return line }
        return line + ", last failure: \(lastFailure)"
    }

    public func discardBuffered() async {
        discardedUntil = max(discardedUntil, now())
        recentFrames?.forgetAll()
        discardOpenSegments()
        keeper.reset()
    }

    func problemLine() -> String? {
        problem ?? lastFailure
    }

    public func frameCounts() -> FrameCounts {
        counts
    }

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
