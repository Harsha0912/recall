import Foundation
import RecallCore

actor StreamRecorder {
    enum Phase: Equatable {
        case off
        case recording
        case needsPermission(String)
        case waiting(String)
    }

    nonisolated let stream: AudioStream
    private let input: any AudioInput
    private let saver: AudioSegmentSaver
    private let timing: RetryTiming
    private let speechCheck: (any SpeechCheck)?
    private let previews: PreviewAudioGate
    private let isAway: @Sendable () -> Bool
    private let now: @Sendable () -> ContinuousClock.Instant
    private var chunker: AudioChunker
    private var queue: ChunkQueue?

    private(set) var phase = Phase.off
    private(set) var savedCount = 0
    private(set) var skippedWithoutSpeech = 0
    private let reportsStreamCounts: Bool
    private var processedSamples = 0
    private var discards = 0
    private var lastSaveError: String?
    private var inputGeneration = 0
    private var wanted = false
    private var running = false
    private var stopDuringStart: String?
    private var discardOnStop = false
    private var startsNewStretch = false
    private var busy = false
    private var starting = false
    private var session = 0
    private var runningSince: ContinuousClock.Instant?
    private var discardedUntil: ContinuousClock.Instant?
    private var offSince: ContinuousClock.Instant?
    private var offDuringStart: [Range<ContinuousClock.Instant>] = []
    private var failuresInARow = 0
    private var runSamples = 0
    private var samplesIn: AsyncStream<AudioSamples?>.Continuation?
    private var drainTask: Task<Void, Never>?
    private var stopWaiters: [CheckedContinuation<Void, Never>] = []
    private var retryTask: Task<Void, Never>?

    init(
        input: any AudioInput,
        saver: AudioSegmentSaver,
        chunker: AudioChunker,
        timing: RetryTiming,
        speechCheck: (any SpeechCheck)? = nil,
        previews: PreviewAudioGate = .shared,
        reportsStreamCounts: Bool = false,
        isAway: @escaping @Sendable () -> Bool,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.stream = chunker.stream
        self.input = input
        self.saver = saver
        self.chunker = chunker
        self.timing = timing
        self.speechCheck = chunker.rules.gatesOnSpeech ? speechCheck : nil
        self.previews = previews
        self.reportsStreamCounts = reportsStreamCounts
        self.isAway = isAway
        self.now = now
        if reportsStreamCounts { self.chunker.enableGateCounts() }
    }

    func turnOn(sendingTo queue: ChunkQueue) async {
        self.queue = queue
        if !wanted, starting {
            if discardOnStop {
                discardedUntil = now()
                discardOnStop = false
            } else if let offSince {
                offDuringStart.append(offSince..<max(offSince, now()))
            }
        }
        offSince = nil
        wanted = true
        if running || retryTask != nil, inputGeneration != input.bufferedGeneration {
            retryTask?.cancel()
            retryTask = nil
            await stopInput(keepingOpenChunk: false)
        }
        guard !running, !busy, retryTask == nil else { return }
        await tryStart()
    }

    func turnOff(keepingOpenChunk keep: Bool) async {
        if wanted, starting { offSince = now() }
        wanted = false
        if !keep {
            discardOnStop = true
            discards += 1
            if stream == .system { chunker.discard() }
        }
        retryTask?.cancel()
        retryTask = nil
        await stopInput(keepingOpenChunk: keep)
        if wanted {
            await tryStart()
        } else {
            phase = .off
            if keep, stream == .system, busy, !starting {
                await withCheckedContinuation { stopWaiters.append($0) }
            }
        }
    }

    var isHoldingAudio: Bool { chunker.isHoldingAudio }

    func discardOpenChunk() {
        discards += 1
        chunker.discard()
        input.discardHeld()
        discardedUntil = now()
    }

    func cutOpenChunkAtNextPause(heardBy cutoff: Date) -> Bool {
        guard wanted, running, !discardOnStop else { return false }
        return chunker.cutAtNextPause(heardBy: cutoff)
    }

    func statusDetails() -> [String] {
        guard case .recording = phase else { return [] }
        guard reportsStreamCounts else { return input.statusDetails() }
        let counts =
            "\(stream.rawValue) totals: processed samples \(processedSamples), "
            + "skipped for no speech \(skippedWithoutSpeech), saved clips \(savedCount)"
        var details = input.statusDetails() + [counts]
        if let gates = chunker.gates, gates.frames > 0 { details.append(gates.line) }
        return details
    }

    func status() -> String {
        let text: String
        switch phase {
        case .off: text = "off"
        case .recording:
            let note = input.statusNote()
            if let reason = input.savingNothing() {
                text =
                    "saving nothing ("
                    + ([reason] + [note].compactMap { $0 }).joined(separator: "; ") + ")"
            } else {
                text = note.map { "recording (\($0))" } ?? "recording"
            }
        case .needsPermission(let name): text = "needs \(name) permission"
        case .waiting(let reason): text = "waiting to retry (\(reason))"
        }
        guard let lastSaveError else { return text }
        return "\(text), last save failed: \(lastSaveError)"
    }

    func retryAfterWait() async {
        guard !Task.isCancelled else { return }
        await tryStart()
    }

    private func tryStart() async {
        retryTask = nil
        while wanted, !running, !busy {
            inputGeneration = input.bufferedGeneration
            if input.allowsBufferedAudio(generation: inputGeneration) {
                await startAttempt()
            }
            if inputGeneration != input.bufferedGeneration {
                retryTask?.cancel()
                retryTask = nil
                continue
            }
            if !running, retryTask == nil { phase = .off }
            return
        }
    }

    private func startAttempt() async {
        if case .missing(let name) = input.permission() {
            phase = .needsPermission(name)
            scheduleRetry(after: timing.permissionCheck)
            return
        }
        busy = true
        starting = true
        defer {
            busy = false
            starting = false
        }
        session += 1
        stopDuringStart = nil
        discardOnStop = false
        offSince = nil
        offDuringStart = []
        let current = session
        let (pieces, continuation) = AsyncStream.makeStream(of: AudioSamples?.self)
        let previews = self.previews
        let isAway = self.isAway
        let stream = self.stream
        do {
            try await input.start(
                generation: inputGeneration,
                isAway: isAway,
                onSamples: { batch in
                    guard !isAway() else {
                        continuation.yield(nil)
                        return
                    }
                    if batch.startsAfterGap { continuation.yield(nil) }
                    guard let excluded = previews.excludedParts(of: batch, in: stream) else {
                        continuation.yield(batch)
                        return
                    }
                    if excluded.count == batch.partCount {
                        continuation.yield(nil)
                        return
                    }
                    var inGap = false
                    for index in 0..<batch.partCount {
                        let part = batch.part(index)
                        if excluded.contains(index) {
                            if !inGap { continuation.yield(nil) }
                            inGap = true
                        } else {
                            inGap = false
                            continuation.yield(
                                AudioSamples(
                                    samples: Array(batch.samples[part.range]),
                                    startedAt: part.startedAt,
                                    heardAt: part.heardAt
                                )
                            )
                        }
                    }
                },
                onStop: { [weak self] reason in
                    Task { await self?.inputStopped(reason, session: current) }
                }
            )
        } catch {
            continuation.finish()
            guard wanted, input.allowsBufferedAudio(generation: inputGeneration) else { return }
            failuresInARow += 1
            phase = .waiting("\(error)")
            scheduleRetry(after: timing.delay(afterFailures: failuresInARow))
            return
        }
        guard wanted, input.allowsBufferedAudio(generation: inputGeneration) else {
            await input.stop()
            continuation.finish()
            if wanted, inputGeneration == input.bufferedGeneration {
                scheduleRetry(after: timing.afterInterruption)
            }
            return
        }
        input.beginBuffering(generation: inputGeneration)
        running = true
        discardOnStop = false
        runningSince = now()
        runSamples = 0
        samplesIn = continuation
        phase = .recording
        drainTask = Task { await self.drain(pieces, session: current) }
        if let reason = stopDuringStart {
            stopDuringStart = nil
            Task { await self.inputStopped(reason, session: current) }
        }
    }

    private func stopInput(keepingOpenChunk keep: Bool) async {
        guard running, !busy else { return }
        busy = true
        defer {
            input.endBuffering(generation: inputGeneration)
            busy = false
            for waiter in stopWaiters { waiter.resume() }
            stopWaiters.removeAll()
        }
        running = false
        await input.stop()
        samplesIn?.finish()
        samplesIn = nil
        let drain = drainTask
        drainTask = nil
        if keep {
            await drain?.value
            if discardOnStop {
                chunker.discard()
            } else if let chunk = chunker.finish() {
                await save(chunk)
            }
        } else {
            session += 1
            drain?.cancel()
            chunker.discard()
        }
    }

    private func inputStopped(_ reason: String, session stopped: Int) async {
        guard stopped == session else { return }
        guard running else {
            stopDuringStart = reason
            return
        }
        await stopInput(keepingOpenChunk: input.allowsBufferedAudio(generation: inputGeneration))
        guard wanted else { return }
        guard input.allowsBufferedAudio(generation: inputGeneration) else {
            await tryStart()
            return
        }
        failuresInARow = heardSteadyAudio ? 1 : failuresInARow + 1
        phase = .waiting(reason)
        scheduleRetry(
            after: failuresInARow == 1
                ? timing.afterInterruption : timing.delay(afterFailures: failuresInARow)
        )
    }

    private var heardSteadyAudio: Bool {
        stream == .mic
            && Double(runSamples) / Double(AudioChunk.transcriptionSampleRate) >= timing.steadyAudio
    }

    private func scheduleRetry(after delay: TimeInterval) {
        guard wanted, input.allowsBufferedAudio(generation: inputGeneration) else {
            phase = .off
            return
        }
        retryTask?.cancel()
        retryTask = Task { [weak self, wait = timing.wait] in
            await wait(delay)
            await self?.retryAfterWait()
        }
    }

    private func drain(_ pieces: AsyncStream<AudioSamples?>, session drained: Int) async {
        var interrupted = false
        for await batch in pieces {
            guard let batch else {
                interrupted = true
                continue
            }
            for index in 0..<batch.partCount {
                guard drained == session else { return }
                guard input.allowsBufferedAudio(generation: inputGeneration) else {
                    chunker.discard()
                    continue
                }
                let piece = batch.part(index)
                guard discardedUntil.map({ piece.heardAt >= $0 }) ?? true else { continue }
                guard !wasOff(piece) else {
                    interrupted = true
                    continue
                }
                guard !discardOnStop else {
                    chunker.discard()
                    continue
                }
                if failuresInARow > 0, let runningSince, now() - runningSince > .seconds(30) {
                    failuresInARow = 0
                }
                if interrupted {
                    interrupted = false
                    if let chunk = chunker.finish() {
                        await save(chunk)
                        guard drained == session, !discardOnStop,
                            discardedUntil.map({ piece.heardAt >= $0 }) ?? true
                        else { continue }
                    }
                    startsNewStretch = true
                }
                if reportsStreamCounts { processedSamples += piece.range.count }
                runSamples += piece.range.count
                for chunk in chunker.appendSlice(
                    batch.samples[piece.range],
                    startingAt: piece.startedAt
                ) {
                    guard drained == session, !discardOnStop else { break }
                    await save(chunk)
                }
                if drained == session, !discardOnStop { await saveReplayCut() }
            }
        }
    }

    private enum Judged {
        case kept(SpeechOutcome?, heardSpeech: Bool)
        case noSpeech
        case invalidated
    }

    private func judge(_ samples: [Float]) async -> Judged {
        guard let speechCheck else { return .kept(nil, heardSpeech: true) }
        var outcome: SpeechOutcome?
        let before = (session, discards)
        chunker.gates?.checks += 1
        chunker.gates?.pending += 1
        let verdict: SpeechVerdict
        if chunker.gates != nil, let detailed = speechCheck as? any DetailedSpeechCheck {
            let result = await detailed.outcome(on: samples)
            outcome = result
            verdict = result.verdict
        } else {
            verdict = await speechCheck.verdict(on: samples)
        }
        chunker.gates?.pending -= 1
        guard before == (session, discards) else {
            chunker.gates?.invalidated += 1
            return .invalidated
        }
        return verdict == .noSpeech ? .noSpeech : .kept(outcome, heardSpeech: verdict == .speech)
    }

    private func saveReplayCut() async {
        guard let head = chunker.replayCutHead else { return }
        let window = max(1, speechCheck?.windowSamples ?? 1)
        let whole = head.prefix(head.count - head.count % window)
        guard !whole.isEmpty else {
            chunker.skipReplayCut()
            return
        }
        switch await judge(Array(whole)) {
        case .kept(let outcome, heardSpeech: true):
            if let chunk = chunker.cutForReplay() { store(chunk, outcome: outcome) }
        case .kept, .noSpeech:
            chunker.skipReplayCut()
        case .invalidated:
            return
        }
    }

    private func wasOff(_ piece: AudioSamples.Part) -> Bool {
        offDuringStart.contains {
            piece.heardAt < $0.upperBound && piece.heardUntil > $0.lowerBound
        }
    }

    private func save(_ chunk: AudioChunk) async {
        var outcome: SpeechOutcome?
        if !chunk.skipsSpeechCheck {
            switch await judge(chunk.samples) {
            case .kept(let known, _):
                outcome = known
            case .noSpeech:
                skippedWithoutSpeech += 1
                return
            case .invalidated:
                return
            }
        }
        store(chunk, outcome: outcome)
    }

    private func store(_ chunk: AudioChunk, outcome: SpeechOutcome?) {
        let permission = input.savePermission(generation: inputGeneration)
        do {
            let segment = try saver.save(chunk, permission: permission)
            var saved = chunk
            saved.audioSegment = segment
            saved.startsNewStretch = startsNewStretch
            if permission.automatic && !permission.allows() {
                if let identity = segment.identity { saver.delete(segments: [identity]) }
                chunker.discard()
                return
            }
            if queue?.send(saved) == true { startsNewStretch = false }
            savedCount += 1
            if let outcome { chunker.gates?.saved(outcome) }
            lastSaveError = nil
        } catch is CancellationError {
            chunker.discard()
        } catch {
            chunker.gates?.saveFailures += 1
            lastSaveError = "\(error)"
            AudioLog.logger.error(
                "could not save audio: \(String(describing: error), privacy: .public)"
            )
        }
    }
}
