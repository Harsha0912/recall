import Foundation
import RecallCore

/// Records one stream (the microphone or system audio): runs its input,
/// cuts the audio into chunks, saves each chunk and queues it for the
/// chunk handler.
///
/// `AudioRecorder` turns it on and off. While on, it keeps trying: a missing
/// permission is checked again every 30 seconds, and a failed or interrupted
/// input is started again after a wait that grows with each failure.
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
    private var chunker: AudioChunker
    private var queue: ChunkQueue?

    private(set) var phase = Phase.off
    private(set) var savedCount = 0
    private var lastSaveError: String?
    /// True while the user wants this stream recorded.
    private var wanted = false
    /// True while the input is delivering audio.
    private var running = false
    /// True while a start or stop is in progress, so they cannot overlap.
    private var busy = false
    /// Goes up each time the input starts or audio is discarded, so audio
    /// that arrives late from an older start is ignored.
    private var session = 0
    private var runningSince = Date.distantPast
    /// Audio that started playing before this time was discarded and is
    /// skipped if it is still on its way from the input.
    private var discardedUntil = Date.distantPast
    private var failuresInARow = 0
    private var samplesIn: AsyncStream<AudioSamples>.Continuation?
    private var drainTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?

    init(
        input: any AudioInput,
        saver: AudioSegmentSaver,
        chunker: AudioChunker,
        timing: RetryTiming
    ) {
        self.stream = chunker.stream
        self.input = input
        self.saver = saver
        self.chunker = chunker
        self.timing = timing
    }

    /// Starts recording, or keeps trying to, until `turnOff`.
    func turnOn(sendingTo queue: ChunkQueue) async {
        self.queue = queue
        wanted = true
        guard !running, !busy, retryTask == nil else { return }
        await tryStart()
    }

    /// Stops recording. With `keepingOpenChunk` the chunk in progress is
    /// saved; without it (pause) it is thrown away.
    func turnOff(keepingOpenChunk keep: Bool) async {
        wanted = false
        retryTask?.cancel()
        retryTask = nil
        await stopInput(keepingOpenChunk: keep)
        if wanted {
            // Turned on again while we were stopping.
            await tryStart()
        } else {
            phase = .off
        }
    }

    /// True while audio is in memory and not yet in a saved chunk.
    var isHoldingAudio: Bool { chunker.isHoldingAudio }

    /// Forgets the chunk in progress and any audio still on its way from
    /// the input, but keeps recording.
    func discardOpenChunk() {
        chunker.discard()
        input.discardHeld()
        discardedUntil = Date()
    }

    /// One short status, such as "recording" or "needs Microphone permission".
    func status() -> String {
        let text: String
        switch phase {
        case .off: text = "off"
        case .recording: text = input.statusNote().map { "recording (\($0))" } ?? "recording"
        case .needsPermission(let name): text = "needs \(name) permission"
        case .waiting(let reason): text = "waiting to retry (\(reason))"
        }
        guard let lastSaveError else { return text }
        return "\(text), last save failed: \(lastSaveError)"
    }

    private func tryStart() async {
        retryTask = nil
        guard wanted, !running, !busy else { return }
        if case .missing(let name) = input.permission() {
            phase = .needsPermission(name)
            scheduleRetry(after: timing.permissionCheck)
            return
        }
        busy = true
        defer { busy = false }
        session += 1
        let current = session
        let (pieces, continuation) = AsyncStream.makeStream(of: AudioSamples.self)
        do {
            try await input.start(
                onSamples: { continuation.yield($0) },
                onStop: { [weak self] reason in
                    Task { await self?.inputStopped(reason, session: current) }
                }
            )
        } catch {
            continuation.finish()
            failuresInARow += 1
            phase = .waiting("\(error)")
            scheduleRetry(after: timing.delay(afterFailures: failuresInARow))
            return
        }
        guard wanted else {
            // Turned off while the input was starting.
            await input.stop()
            continuation.finish()
            return
        }
        running = true
        runningSince = Date()
        samplesIn = continuation
        phase = .recording
        drainTask = Task { await self.drain(pieces, session: current) }
    }

    private func stopInput(keepingOpenChunk keep: Bool) async {
        guard running, !busy else { return }
        busy = true
        defer { busy = false }
        running = false
        await input.stop()
        samplesIn?.finish()
        samplesIn = nil
        let drain = drainTask
        drainTask = nil
        if keep {
            // Let the audio already received reach the chunker first.
            await drain?.value
            if let chunk = chunker.finish() {
                save(chunk)
            }
        } else {
            session += 1
            drain?.cancel()
            chunker.discard()
        }
    }

    /// The input stopped by itself. Save what we have and start it again soon.
    private func inputStopped(_ reason: String, session stopped: Int) async {
        guard stopped == session, running else { return }
        await stopInput(keepingOpenChunk: true)
        failuresInARow += 1
        phase = .waiting(reason)
        scheduleRetry(
            after: failuresInARow == 1
                ? timing.afterInterruption : timing.delay(afterFailures: failuresInARow)
        )
    }

    private func scheduleRetry(after delay: TimeInterval) {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.tryStart()
        }
    }

    /// Feeds audio from the input to the chunker until the input stops.
    private func drain(_ pieces: AsyncStream<AudioSamples>, session drained: Int) async {
        for await piece in pieces {
            guard drained == session else { return }
            guard piece.startedAt >= discardedUntil else { continue }
            if failuresInARow > 0, Date().timeIntervalSince(runningSince) > 30 {
                failuresInARow = 0
            }
            for chunk in chunker.append(piece.samples, startingAt: piece.startedAt) {
                save(chunk)
            }
        }
    }

    private func save(_ chunk: AudioChunk) {
        do {
            let segment = try saver.save(chunk)
            savedCount += 1
            lastSaveError = nil
            var saved = chunk
            saved.audioSegmentID = segment.id
            queue?.send(saved)
        } catch {
            lastSaveError = "\(error)"
            AudioLog.logger.error(
                "could not save audio: \(String(describing: error), privacy: .public)"
            )
        }
    }
}
