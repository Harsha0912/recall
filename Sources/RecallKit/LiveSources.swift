import Foundation
import RecallAudio
import RecallCore
import RecallScreen
import RecallStorage

public actor LiveSources {
    public struct Report: Equatable, Sendable {
        public var running: Bool
        public var stillStopping: [String]
    }

    public static let stopTimeout: TimeInterval = 10

    public nonisolated let sources: [any CaptureSource]
    private var observation: RecordingObservation?
    private var failures: [String: String] = [:]
    private var lastWork: Task<Void, Never>?
    private var handledDiscardRequest: Date?
    private let onDiscard: @Sendable (Date) -> Void
    private let stopWait: @Sendable (TimeInterval) async throws -> Void
    private var driveSignInPaused = false
    private var started = false
    private var startedControl: RecordingControl?
    private var stillStopping: Set<Int> = []
    private var lateStops: [Int: Task<Void, Never>] = [:]
    private var reportHandler: (@Sendable (Report) -> Void)?

    public init(
        sources: [any CaptureSource],
        onDiscard: @escaping @Sendable (Date) -> Void = { _ in },
        stopWait: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        self.sources = sources
        self.stopWait = stopWait
        self.onDiscard = onDiscard
    }

    public func onReport(_ handler: @escaping @Sendable (Report) -> Void) {
        reportHandler = handler
    }

    public func report() -> Report {
        Report(
            running: started,
            stillStopping: stillStopping.sorted().map { sources[$0].name }
        )
    }

    public func lateStopsFinished() async {
        for task in lateStops.values {
            await task.value
        }
    }

    public static func standard(
        context: CaptureContext,
        screenText: ScreenTextSource,
        isAway: @escaping @Sendable () -> Bool = { false },
        audioAway: @escaping @Sendable () -> Bool = { false },
        frames: RecentFrames? = nil
    ) -> [any CaptureSource] {
        let detection = BrowserDetection(config: context.config)
        let transcription = TranscribingChunkHandler(context: context)
        return [
            screenText,
            AudioRecorder(
                context: context,
                chunkHandler: transcription,
                silencedApps: {
                    [exclusions = context.config.exclusions, memory = WindowRecords()] in
                    await SystemAudioPrivacy.silence(
                        exclusions: exclusions,
                        memory: memory,
                        detection: detection
                    )
                },
                windowEvents: BrowserWindowEvents(
                    host: LiveBrowserWatchHost(
                        detection: detection,
                        exclusions: context.config.exclusions
                    )
                ),
                watchesSleep: false,
                speechCheck: SileroSpeechCheck(),
                isAway: audioAway
            ),
            FrameRecorder(context: context, isAway: isAway, recentFrames: frames),
            TranscriptionStatusSource(handler: transcription, database: context.database),
        ]
    }

    public func start(control: RecordingControl) async {
        await inOrder { await self.startNow(control: control) }
    }

    private func startNow(control: RecordingControl) async {
        observation?.cancel()
        observation = control.observe { [weak self] _ in
            Task { await self?.follow(control) }
        }
        let state = control.currentOrPaused()
        handledDiscardRequest = state.discardBuffersRequestedAt
        startedControl = control
        for (index, source) in sources.enumerated() where !stillStopping.contains(index) {
            await startOne(source, state: state)
        }
        started = true
    }

    private func startOne(_ source: any CaptureSource, state: RecordingState) async {
        await source.apply(captureState(state))
        do {
            try await source.start()
            failures[source.name] = nil
        } catch {
            failures[source.name] = "\(error)"
        }
    }

    func follow(_ control: RecordingControl) async {
        await inOrder {
            let state = control.currentOrPaused()
            await self.applyNow(state)
            await self.discardIfAsked(state)
        }
    }

    private func discardIfAsked(_ state: RecordingState) async {
        guard let request = state.discardBuffersRequestedAt, request != handledDiscardRequest
        else { return }
        handledDiscardRequest = request
        await discardNow()
        onDiscard(request)
    }

    public func discardBuffered() async {
        await inOrder { await self.discardNow() }
    }

    private func discardNow() async {
        for (index, source) in sources.enumerated() {
            if stillStopping.contains(index) {
                Task { await source.discardBuffered() }
            } else {
                await source.discardBuffered()
            }
        }
    }

    public func apply(_ state: RecordingState) async {
        await inOrder { await self.applyNow(state) }
    }

    package func setDriveSignInPaused(_ paused: Bool, control: RecordingControl) async {
        await inOrder { await self.setDrivePauseNow(paused, control: control) }
    }

    private func setDrivePauseNow(_ paused: Bool, control: RecordingControl) async {
        driveSignInPaused = paused
        await applyNow(control.currentOrPaused())
    }

    private func captureState(_ requested: RecordingState) -> RecordingState {
        guard driveSignInPaused else { return requested }
        var state = requested
        state.holdForDriveSignIn()
        return state
    }

    private func applyNow(_ requested: RecordingState) async {
        let state = captureState(requested)
        for (index, source) in sources.enumerated() {
            if stillStopping.contains(index) && !driveSignInPaused {
                Task { await source.apply(state) }
            } else {
                await source.apply(state)
            }
        }
    }

    private func inOrder(_ work: @escaping @Sendable () async -> Void) async {
        let previous = lastWork
        let current = Task {
            await previous?.value
            await work()
        }
        lastWork = current
        await current.value
    }

    public func stop() async {
        await inOrder { await self.stopNow() }
    }

    private func stopNow() async {
        observation?.cancel()
        observation = nil
        started = false
        for index in sources.indices.reversed() where !stillStopping.contains(index) {
            let source = sources[index]
            let stopping = Task { await source.stop() }
            let inTime = await StopDeadline.finishes(
                stopping,
                within: Self.stopTimeout,
                wait: stopWait
            )
            guard !inTime else { continue }
            stillStopping.insert(index)
            lateStops[index] = Task {
                await stopping.value
                await self.stopFinishedLate(index)
            }
        }
    }

    private func stopFinishedLate(_ index: Int) async {
        await inOrder { await self.rejoin(index) }
    }

    private func rejoin(_ index: Int) async {
        stillStopping.remove(index)
        lateStops[index] = nil
        if started, let control = startedControl {
            await startOne(sources[index], state: control.currentOrPaused())
        }
        reportHandler?(report())
    }

    public func statusLines() async -> [String] {
        var lines: [String] = []
        for (index, source) in sources.enumerated() {
            if stillStopping.contains(index) {
                lines.append(
                    "\(source.name): stop still running after \(Int(Self.stopTimeout)) s"
                )
            } else if let failure = failures[source.name] {
                lines.append("\(source.name): failed to start: \(failure)")
            } else {
                lines.append("\(source.name): \(await source.statusLine())")
                lines += await source.statusDetails().map { "  " + $0 }
            }
        }
        return lines
    }
}
