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
    private nonisolated let reporters: [any StatusSource]
    private var observation: RecordingObservation?
    private var failures: [String: String] = [:]
    private var lastWork: Task<Void, Never>?
    private var handledDiscardRequest: Date?
    private let onDiscard: @Sendable (Date?) -> Void
    private let stopWait: @Sendable (TimeInterval) async throws -> Void
    private var started = false
    private var startedControl: RecordingControl?
    private var stillStopping: Set<Int> = []
    private var lateStops: [Int: Task<Void, Never>] = [:]
    private var reportHandler: (@Sendable (Report) -> Void)?

    public init(
        sources: [any StatusSource],
        onDiscard: @escaping @Sendable (Date?) -> Void = { _ in },
        stopWait: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        self.reporters = sources
        self.sources = sources.compactMap { $0 as? any CaptureSource }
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
    ) -> [any StatusSource] {
        guard let launch = VerificationLaunch.current else { return [] }
        let detection = BrowserDetection(config: context.config)
        let transcription = TranscribingChunkHandler(context: context)
        return [
            screenText,
            AudioRecorder(
                context: context,
                chunkHandler: transcription,
                options: launch.audio,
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
                reportsStreamCounts: VerificationLaunch.marked,
                isAway: audioAway
            ),
            FrameRecorder(
                context: context,
                isAway: isAway,
                recentFrames: frames,
                reportsSurveyCounts: VerificationLaunch.marked
            ),
            TranscriptionStatusSource(handler: transcription, database: context.database),
        ]
    }

    public func start(control: RecordingControl) async {
        await inOrder { await self.startNow(control: control) }
    }

    private func startNow(control: RecordingControl) async {
        observation?.cancel()
        let watcher = control.observe { [weak self] _ in
            Task { await self?.follow(control) }
        }
        observation = watcher
        let state = watcher.initial
        handledDiscardRequest = state.discardBuffersRequestedAt
        startedControl = control
        for (index, source) in sources.enumerated() where !stillStopping.contains(index) {
            await startOne(source, state: state)
        }
        started = true
    }

    private func startOne(_ source: any CaptureSource, state: RecordingState) async {
        await source.apply(state)
        do {
            try await source.start()
            failures[source.name] = nil
        } catch {
            failures[source.name] = "\(error)"
        }
    }

    private func currentState(_ control: RecordingControl) -> RecordingState {
        let state = control.currentOrPaused()
        observation?.recheckIfDifferent(from: state)
        return state
    }

    func follow(_ control: RecordingControl) async {
        await inOrder {
            let state = await self.currentState(control)
            await self.applyNow(state)
            await self.discardIfAsked(state)
        }
    }

    private func discardIfAsked(_ state: RecordingState) async {
        guard let request = state.discardBuffersRequestedAt, request != handledDiscardRequest
        else { return }
        handledDiscardRequest = request
        await discardNow()
        onDiscard(stillStopping.isEmpty ? request : nil)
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

    public func saveBuffered(
        capturedIn ranges: [ClosedRange<Date>],
        isWanted: @escaping @Sendable () async -> Bool = { true }
    ) async {
        let previous = lastWork
        let begin = Task { () -> [Task<Void, Never>] in
            await previous?.value
            guard await isWanted() else { return [] }
            return await self.beginSaves(ranges)
        }
        lastWork = Task { _ = await begin.value }
        for save in await begin.value {
            await save.value
        }
    }

    private func beginSaves(_ ranges: [ClosedRange<Date>]) async -> [Task<Void, Never>] {
        guard started, let control = startedControl else { return [] }
        let state = currentState(control)
        guard !state.paused, state.discardBuffersRequestedAt == handledDiscardRequest else {
            return []
        }
        var saves: [Task<Void, Never>] = []
        for (index, source) in sources.enumerated() where !stillStopping.contains(index) {
            if let save = await source.saveBuffered(capturedIn: ranges) { saves.append(save) }
        }
        return saves
    }

    public func apply(_ state: RecordingState) async {
        await inOrder { await self.applyNow(state) }
    }

    private func applyNow(_ state: RecordingState) async {
        for (index, source) in sources.enumerated() {
            if stillStopping.contains(index) {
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
            await startOne(sources[index], state: currentState(control))
        }
        reportHandler?(report())
    }

    public func statusLines() async -> [String] {
        var lines: [String] = []
        for source in reporters {
            let index = sources.firstIndex { $0 === source }
            if let index, stillStopping.contains(index) {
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
