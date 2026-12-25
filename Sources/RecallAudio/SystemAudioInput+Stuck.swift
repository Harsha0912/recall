import Foundation

final class SpareCapture: @unchecked Sendable {
    enum Signal: Sendable {
        case sound
        case failed
        case ended
    }

    static let soundBeforeSwitch: Duration = .milliseconds(300)

    let id: Int
    let filter: SystemAudioFilter
    private let lock = NSLock()
    private let signals = AsyncStream<Signal>.makeStream()
    private var opening: Task<Void, any Error>?
    private var soundHeard: Duration = .zero
    private var piecesHeard = false
    private var ended = false

    init(id: Int, filter: SystemAudioFilter) {
        self.id = id
        self.filter = filter
    }

    var hasEnded: Bool { lock.withLock { ended } }

    var heardPieces: Bool { lock.withLock { piecesHeard } }

    func open(_ work: @escaping @Sendable () async throws -> Void) -> Task<Void, any Error> {
        lock.withLock {
            let task = Task { try await work() }
            opening = task
            if ended { task.cancel() }
            return task
        }
    }

    func heard(_ piece: AudioSamples) {
        lock.withLock {
            guard !piece.samples.isEmpty, !ended else { return }
            piecesHeard = true
            guard !piece.samples.allSatisfy({ $0 == 0 }) else { return }
            soundHeard += .seconds(piece.seconds)
            if soundHeard >= Self.soundBeforeSwitch { signals.continuation.yield(.sound) }
        }
    }

    func fail() {
        signals.continuation.yield(.failed)
    }

    func end() {
        let opening = lock.withLock { () -> Task<Void, any Error>? in
            guard !ended else { return nil }
            ended = true
            return self.opening
        }
        opening?.cancel()
        signals.continuation.yield(.ended)
    }

    func nextSignal() async -> Signal {
        for await signal in signals.stream { return hasEnded ? .ended : signal }
        return .ended
    }
}

extension SystemAudioInput {
    static let onlySilence = "only silence arrives while an app plays"
    static let soundMissing = "an app plays, but its sound does not arrive"

    var isMissingSound: Bool {
        stuck.isStuck
            || (stuck.isSuspect && spare != nil && !stuck.isTrying && !stuck.secondHeardZeros)
    }

    private var awaitsCheck: Bool { surveyAgain || !windowEventTimes.isEmpty }

    func lookForStuckCapture(session current: Int) {
        let (needsRead, begins, isLate) = lock.withLock { () -> (Bool, Bool, Bool) in
            guard session == current, case .only = filter, stuck.hearsZeros, outputWatch != nil
            else { return (false, false, false) }
            let begins = stuck.beginRead()
            return (true, begins, stuck.isReadLate)
        }
        if isLate {
            AudioLog.logger.error("the list of apps with sound is still being read")
        }
        guard needsRead else {
            tryIfStuck(session: current)
            return
        }
        guard begins else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            _ = try? checkPlayback(of: [], surveyedAt: now(), session: current)
            tryIfStuck(session: current)
            lock.withLock { stuck.endRead() }
        }
    }

    private func tryIfStuck(session current: Int) {
        let (applied, playing) = lock.withLock { () -> (SystemAudioFilter?, [AudioProcess]) in
            guard session == current, let filter = steadyFilter(), stuck.hearsZeros else {
                return (nil, [])
            }
            return (filter, history.playing)
        }
        guard let applied else { return }
        let plays = !playing.isEmpty && allowedAppPlays(in: playing, through: applied)
        lock.withLock {
            guard session == current, steadyFilter() == applied else { return }
            stuck.allowedAppPlays(plays, at: now())
            guard plays else {
                spare?.end()
                return
            }
            guard spare == nil, endingSession != current, !awaitsCheck, !keepsOldNames,
                stuck.shouldTry(at: now())
            else { return }
            stuck.beginTry()
            sparesOpened += 1
            let next = SpareCapture(id: sparesOpened, filter: applied)
            spare = next
            let (generation, epoch) = (captureGeneration, streamEpoch)
            spareTask = Task {
                await self.trySpare(next, session: current, generation: generation, epoch: epoch)
            }
        }
    }

    private func allowedAppPlays(
        in processes: [AudioProcess],
        through filter: SystemAudioFilter
    ) -> Bool {
        switch filter {
        case .hearingNothing: return false
        case .only(let app): return StuckCaptureWatch.plays(app, in: processes)
        case .naming(let named):
            return named.contains { StuckCaptureWatch.plays($0, in: processes) }
        case .leavingOut(let excluded):
            let names = Dictionary(
                runningApps().map { ($0.processID, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            return StuckCaptureWatch.allowedAppPlays(
                in: processes,
                excluding: excluded.map { names[$0] ?? ListedApp(processID: $0, bundleID: "") },
                ownProcessID: ProcessInfo.processInfo.processIdentifier
            )
        }
    }

    private func steadyFilter() -> SystemAudioFilter? {
        guard sourceStarted, let filter, filter != .hearingNothing, appliedFilter == filter,
            filterTask == nil, !updateInFlight, !needsFilterSurvey, blockedRestart == nil,
            !surveyCalls.anyOverdue
        else { return nil }
        return filter
    }

    private func trySpare(
        _ spare: SpareCapture,
        session current: Int,
        generation: Int,
        epoch: Int
    ) async {
        let authorized: @Sendable () -> Bool = { [weak self] in
            guard let self, self.inspectionGeneration(session: current) == generation else {
                return false
            }
            return self.lock.withLock { self.allows(spare, session: current) }
        }
        let mayOpen: @Sendable () -> Bool = { [weak self] in
            guard authorized(), let self, self.lock.withLock({ !self.awaitsCheck }) else {
                spare.end()
                return false
            }
            return true
        }
        let opening = spare.open { [weak self, source] in
            guard mayOpen() else { throw CancellationError() }
            try await source.openSpare(
                session: current,
                filter: spare.filter,
                authorized: mayOpen,
                onSamples: { [weak self] in
                    self?.spareHeard($0, from: spare, session: current, epoch: epoch)
                },
                onStop: { [weak self] in
                    spare.fail()
                    self?.captureStopped($0, capture: spare.id, session: current)
                }
            )
        }
        var outcome = await listen(to: spare, opening: opening)
        var closing: Task<Void, Never>?
        if outcome == .heardSound {
            closing = authorized() ? switchCaptures(to: spare, session: current) : nil
            if closing == nil { outcome = .interrupted }
        }
        let ended = outcome
        lock.withLock { stuck.endTry(ended, at: now()) }
        AudioLog.logger.log(
            "system audio second capture: \(String(describing: ended), privacy: .public)"
        )
        if let closing {
            await closing.value
        } else {
            spare.end()
            await source.closeSpare()
            _ = await opening.result
        }
        lock.withLock {
            if self.spare === spare { self.spare = nil }
        }
    }

    private func listen(
        to spare: SpareCapture,
        opening: Task<Void, any Error>
    ) async -> StuckCaptureWatch.Outcome {
        switch await sourceDeadline.run({ try await opening.value }) {
        case .finished: break
        case .failed: return spare.hasEnded ? .interrupted : .failed
        case .timedOut: return .failed
        }
        switch await listenDeadline.run({ await spare.nextSignal() }) {
        case .finished(.sound): return .heardSound
        case .finished(.ended): return .interrupted
        case .finished(.failed), .failed: return .failed
        case .timedOut: return spare.heardPieces ? .onlyZeros : .failed
        }
    }

    private func allows(_ spare: SpareCapture, session current: Int) -> Bool {
        session == current && self.spare === spare && !spare.hasEnded
            && steadyFilter() == spare.filter
    }

    private func switchCaptures(
        to spare: SpareCapture,
        session current: Int
    ) -> Task<Void, Never>? {
        lock.withLock {
            guard allows(spare, session: current), stuck.isSuspect,
                endingSession != current, audioEpoch() == streamEpoch,
                allowsMeetingAudio(generation: captureGeneration),
                let closing = source.switchToSpare(session: current)
            else { return nil }
            liveCapture = spare.id
            liveFrom = stuck.heardUntil
            held.missEarlierSound()
            return closing
        }
    }

    private func spareHeard(
        _ piece: AudioSamples,
        from spare: SpareCapture,
        session current: Int,
        epoch: Int
    ) {
        let interrupted = audioEpoch() != epoch
        let away = lock.withLock { sessionAway }()
        let isLive = lock.withLock { () -> Bool in
            guard session == current else { return false }
            if away { edge.away() }
            if liveCapture == spare.id { return true }
            guard !interrupted, !away, allows(spare, session: current),
                allowsMeetingAudio(generation: captureGeneration)
            else {
                spare.end()
                return false
            }
            spare.heard(piece)
            return false
        }
        guard isLive else { return }
        guard !interrupted else {
            reportStop(
                "system audio interrupted",
                session: current,
                discardHeld: true,
                because: .paused
            )
            return
        }
        received(piece, session: current, away: away, capture: spare.id)
    }

    func captureStopped(_ reason: String, capture: Int, session current: Int) {
        guard lock.withLock({ session == current && liveCapture == capture }) else { return }
        interrupted(session: current)
        reportStop(reason, session: current, because: .recording)
    }

    func endSpareWithSession() -> Task<Void, Never>? {
        spare?.end()
        stuck.startOver(at: now())
        liveCapture = 0
        liveFrom = nil
        defer { spareTask = nil }
        return spare == nil ? nil : spareTask
    }

    func waitForSpare(_ closing: Task<Void, Never>?) async {
        guard let closing else { return }
        _ = await sourceDeadline.run { await closing.value }
    }
}
