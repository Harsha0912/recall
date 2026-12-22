import Foundation
import RecallAudio
import RecallCore
import RecallScreen
import RecallStorage
import os

public actor LiveSources {
    public struct Report: Equatable, Sendable {
        public var running: Bool
        public var stillStopping: [String]
        public var trouble: SourceTrouble
    }

    public static let stopTimeout: TimeInterval = 10
    static let longestRetryWait: TimeInterval = 15
    public static let firstStartRetry: TimeInterval = 2
    public static let longestStartRetry: TimeInterval = 60

    private struct Retry {
        let at: Date
        var asks: [(ranges: [ClosedRange<Date>], isWanted: @Sendable () async -> Bool)]
        let task: Task<Void, Never>
    }

    private struct StartRetry {
        let run: Int
        var failures: Int
        var delay: TimeInterval?
        var timer: Task<Void, Never>?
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
    private var changeHandler: (@Sendable () -> Void)?
    private var startRetries: [Int: StartRetry] = [:]
    private nonisolated let startRuns = OSAllocatedUnfairLock(initialState: 0)
    private var retry: Retry?
    private var retryDrops = 0
    private let now: @Sendable () -> Date
    private let retryWait: @Sendable (TimeInterval) async -> Void
    private let startRetryWait: @Sendable (TimeInterval) async throws -> Void

    public init(
        sources: [any StatusSource],
        onDiscard: @escaping @Sendable (Date?) -> Void = { _ in },
        stopWait: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        },
        now: @escaping @Sendable () -> Date = { Date() },
        retryWait: @escaping @Sendable (TimeInterval) async -> Void = {
            try? await Task.sleep(for: .seconds($0))
        },
        startRetryWait: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        self.reporters = sources
        self.sources = sources.compactMap { $0 as? any CaptureSource }
        self.stopWait = stopWait
        self.onDiscard = onDiscard
        self.now = now
        self.retryWait = retryWait
        self.startRetryWait = startRetryWait
    }

    public func onChange(_ handler: @escaping @Sendable () -> Void) {
        changeHandler = handler
    }

    public func report() async -> Report {
        var lines: [String] = []
        for source in sources where started && SourceTrouble.sources.contains(source.name) {
            lines.append(await line(of: source).text)
        }
        return Report(
            running: started,
            stillStopping: stillStopping.sorted().map { sources[$0].name },
            trouble: SourceTrouble(lines: lines)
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
        dropStartRetries()
        observation?.cancel()
        let watcher = control.observe { [weak self] _ in
            Task { await self?.follow(control) }
        }
        observation = watcher
        let state = watcher.initial
        handledDiscardRequest = state.discardBuffersRequestedAt
        startedControl = control
        for index in sources.indices where !stillStopping.contains(index) {
            await startOne(index, state: state)
        }
        started = true
    }

    private func startOne(_ index: Int, state: RecordingState) async {
        await sources[index].apply(state)
        do {
            try await sources[index].start()
            startWorked(index)
        } catch {
            startFailed(index, because: error)
        }
    }

    public static func startRetryDelay(afterFailures failures: Int) -> TimeInterval {
        let doublings = Double(max(0, min(failures - 1, 10)))
        return min(longestStartRetry, firstStartRetry * pow(2, doublings))
    }

    private func startWorked(_ index: Int) {
        startRetries.removeValue(forKey: index)?.timer?.cancel()
        failures[sources[index].name] = nil
    }

    private func startFailed(_ index: Int, because error: any Error) {
        failures[sources[index].name] = "\(error)"
        startRetries[index]?.timer?.cancel()
        let count = (startRetries[index]?.failures ?? 0) + 1
        let delay = Self.startRetryDelay(afterFailures: count)
        let run = startRun
        let timer = Task { [weak self, startRetryWait] in
            do { try await startRetryWait(delay) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.startRetryDue(index, run: run)
        }
        startRetries[index] = StartRetry(run: run, failures: count, delay: delay, timer: timer)
    }

    private var startRun: Int { startRuns.withLock { $0 } }

    public nonisolated func endStartRetries() {
        startRuns.withLock { $0 += 1 }
    }

    private func dropStartRetries() {
        endStartRetries()
        for retry in startRetries.values { retry.timer?.cancel() }
        startRetries = [:]
    }

    private func holdStartRetry(_ index: Int) {
        guard startRetries[index]?.delay != nil else { return }
        defer { changeHandler?() }
        startRetries[index]?.timer?.cancel()
        startRetries[index]?.timer = nil
        startRetries[index]?.delay = nil
    }

    private func startRetryDue(_ index: Int, run: Int) async {
        await inOrder { await self.startAgain(index, run: run) }
    }

    private func startAgain(_ index: Int, run: Int) async {
        guard run == startRun, started, startRetries[index] != nil, let control = startedControl
        else { return }
        defer { changeHandler?() }
        let source = sources[index]
        var held = currentState(control)
        guard await source.mayStartAgain(held) else {
            holdStartRetry(index)
            return
        }
        held.paused = true
        await source.apply(held)
        guard run == startRun else { return }
        do {
            try await source.start()
        } catch {
            if run == startRun { startFailed(index, because: error) }
            return
        }
        guard run == startRun else { return }
        startWorked(index)
        let state = currentState(control)
        guard await source.mayStartAgain(state), run == startRun else { return }
        await source.apply(state)
    }

    private func followStartRetries(_ state: RecordingState) async {
        for index in startRetries.keys.sorted() {
            if await !sources[index].mayStartAgain(state) {
                holdStartRetry(index)
            } else if let retry = startRetries[index], retry.delay == nil {
                await startAgain(index, run: retry.run)
            }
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
            await self.followStartRetries(state)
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
        dropStartRetries()
        await inOrder { await self.stopNow() }
    }

    private func stopNow() async {
        dropRetry()
        dropStartRetries()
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
            await startOne(index, state: currentState(control))
        }
        changeHandler?()
    }

    public func statusLines() async -> [String] {
        var lines: [String] = []
        for source in reporters {
            let line = await line(of: source)
            lines.append(line.text)
            if line.isOwn {
                lines += await source.statusDetails().map { "  " + $0 }
            }
        }
        return lines
    }

    private func line(of source: any StatusSource) async -> (text: String, isOwn: Bool) {
        let index = sources.firstIndex { $0 === source }
        if let index, stillStopping.contains(index) {
            return (
                "\(source.name): stop still running after \(Int(Self.stopTimeout)) s", false
            )
        }
        if let failure = failures[source.name] {
            let next = index.flatMap { startRetries[$0] }.map { retry in
                retry.delay.map { ", trying again in \(Int($0.rounded(.up))) s" }
                    ?? ", trying again when recording resumes"
            }
            return ("\(source.name): failed to start: \(failure)\(next ?? "")", false)
        }
        return ("\(source.name): \(await source.statusLine())", true)
    }
}
