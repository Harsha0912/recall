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
    static let longestRetryWait: TimeInterval = 15

    private struct Retry {
        let at: Date
        var asks: [(ranges: [ClosedRange<Date>], isWanted: @Sendable () async -> Bool)]
        let task: Task<Void, Never>
    }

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
    private var retry: Retry?
    private var retryDrops = 0
    private let now: @Sendable () -> Date
    private let retryWait: @Sendable (TimeInterval) async -> Void

    public init(
        sources: [any StatusSource],
        onDiscard: @escaping @Sendable (Date?) -> Void = { _ in },
        stopWait: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        },
        now: @escaping @Sendable () -> Date = { Date() },
        retryWait: @escaping @Sendable (TimeInterval) async -> Void = {
            try? await Task.sleep(for: .seconds($0))
        }
    ) {
        self.reporters = sources
        self.sources = sources.compactMap { $0 as? any CaptureSource }
        self.stopWait = stopWait
        self.onDiscard = onDiscard
        self.now = now
        self.retryWait = retryWait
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
        audioEpoch: @escaping @Sendable () -> Int? = { 0 },
        savedControl: @escaping @Sendable () -> RecordingState = { RecordingState(callMode: true) },
        hearsBrowser: @escaping @Sendable () -> Bool = { false },
        frames: RecentFrames? = nil,
        liveCoverage: CaptureCoverage? = nil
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
                        exclusions: SystemAudioPrivacy.exclusions(
                            exclusions,
                            hearsBrowser: hearsBrowser()
                        ),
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
                isAway: audioAway,
                audioEpoch: audioEpoch,
                savedControl: savedControl
            ),
            FrameRecorder(
                context: context,
                isAway: isAway,
                recentFrames: frames,
                reportsSurveyCounts: VerificationLaunch.marked,
                liveCoverage: liveCoverage,
                savedControl: savedControl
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
        dropRetry()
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
        let asks = [(ranges: ranges, isWanted: isWanted)]
        guard let later = await saveInOrder(asks) else { return }
        await retryLater(later, isWanted: isWanted).value
    }

    private func saveInOrder(
        _ asks: [(ranges: [ClosedRange<Date>], isWanted: @Sendable () async -> Bool)]
    ) async -> EarlySaveRetry? {
        let previous = lastWork
        let begin = Task { () -> EarlySaveAnswers in
            await previous?.value
            var wanted: [ClosedRange<Date>] = []
            for ask in asks {
                if await ask.isWanted() { wanted += ask.ranges }
            }
            guard !wanted.isEmpty else { return EarlySaveAnswers() }
            return await self.beginSaves(wanted)
        }
        lastWork = Task { _ = await begin.value }
        let began = await begin.value
        for save in began.saves {
            await save.value
        }
        guard began.drops == retryDrops else { return nil }
        return began.retry
    }

    private func retryLater(
        _ later: EarlySaveRetry,
        isWanted: @escaping @Sendable () async -> Bool
    ) -> Task<Void, Never> {
        if var pending = retry {
            pending.asks.append((later.ranges, isWanted))
            retry = pending
            return pending.task
        }
        let task = Task { await self.fireRetry() }
        retry = Retry(at: later.at, asks: [(later.ranges, isWanted)], task: task)
        return task
    }

    private func dropRetry() {
        retryDrops += 1
        retry?.task.cancel()
        retry = nil
    }

    private func fireRetry() async {
        guard let first = retry else { return }
        var at = first.at
        for attempt in 0..<2 {
            await wait(until: at)
            guard let due = retry, due.task == first.task else { return }
            retry = nil
            let drops = retryDrops
            guard let later = await saveInOrder(due.asks), attempt == 0, later.at > at,
                retry == nil, retryDrops == drops
            else { return }
            retry = Retry(at: later.at, asks: due.asks, task: first.task)
            at = later.at
        }
    }

    private func wait(until at: Date) async {
        for _ in 0..<2 {
            let delay = at.timeIntervalSince(now())
            guard delay > 0, !Task.isCancelled else { return }
            await retryWait(min(delay, Self.longestRetryWait))
        }
    }

    private struct EarlySaveAnswers {
        var saves: [Task<Void, Never>] = []
        var retry: EarlySaveRetry?
        var drops = 0
    }

    private func beginSaves(_ ranges: [ClosedRange<Date>]) async -> EarlySaveAnswers {
        guard started, let control = startedControl else { return EarlySaveAnswers() }
        let state = currentState(control)
        guard !state.paused, state.discardBuffersRequestedAt == handledDiscardRequest else {
            return EarlySaveAnswers()
        }
        var answers = EarlySaveAnswers(drops: retryDrops)
        for (index, source) in sources.enumerated() where !stillStopping.contains(index) {
            let answer = await source.askToSaveBuffered(capturedIn: ranges)
            if let save = answer.save { answers.saves.append(save) }
            guard let later = answer.retry else { continue }
            let at = max(answers.retry?.at ?? later.at, later.at)
            answers.retry = EarlySaveRetry(
                at: at,
                ranges: (answers.retry?.ranges ?? []) + later.ranges
            )
        }
        return answers
    }

    @discardableResult
    public func saveSpeechAtNextPause(
        heardBy cutoff: Date,
        isWanted: @escaping @Sendable () async -> Bool = { true }
    ) async -> Bool {
        let previous = lastWork
        let ask = Task { () -> Bool in
            await previous?.value
            guard await isWanted() else { return false }
            return await self.askForSpeech(heardBy: cutoff)
        }
        lastWork = Task { _ = await ask.value }
        return await ask.value
    }

    private func askForSpeech(heardBy cutoff: Date) async -> Bool {
        guard started, let control = startedControl else { return false }
        let state = currentState(control)
        guard !state.paused, state.discardBuffersRequestedAt == handledDiscardRequest else {
            return false
        }
        var taken = false
        for (index, source) in sources.enumerated() where !stillStopping.contains(index) {
            if await source.saveSpeechAtNextPause(heardBy: cutoff) { taken = true }
        }
        return taken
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
        dropRetry()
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
