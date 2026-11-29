import Foundation
import OSLog
import RecallCore
import RecallStorage

/// Transcribes the chunks of one stream, one at a time and in order.
///
/// Chunks wait in a short queue. When the queue is full, a chunk whose audio
/// is already saved is not kept in memory: it stays in the database as a
/// pending audio segment, and the worker transcribes it from the saved file
/// once it has caught up (see StreamWorker+CatchUp.swift). A chunk with no
/// saved audio makes the caller wait for room instead, so nothing is dropped
/// either way.
actor StreamWorker {
    let stream: AudioStream
    let transcriber: ChunkTranscriber
    let saver: TranscriptSaver
    let storedAudio: (any StoredAudioReader)?
    private let relabeler: StretchRelabeler?
    private let capacity: Int

    var labels: SpeakerLabels
    private var queue: [AudioChunk] = []
    private var roomWaiters: [CheckedContinuation<Void, Never>] = []
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var isRunning = false
    private var stretch: SpeechStretch?
    /// Saved audio of this stream may still need transcribing. True at
    /// start, so audio left over from the last run is picked up too.
    var needsCatchUp = true
    /// Saved segments the catch-up should not try again this session (the
    /// file could not be read, or the engine heard nothing in audio with
    /// sound). They stay pending in the database, so the next launch or
    /// `recall transcribe --pending` tries them again.
    var skippedSegments: Set<Int64> = []
    let logger = Logger(subsystem: "io.github.harsha0912.recall", category: "transcription")
    var counts = TranscriptionCounts()

    init(
        stream: AudioStream,
        transcriber: ChunkTranscriber,
        saver: TranscriptSaver,
        storedAudio: (any StoredAudioReader)?,
        stretchDiarizer: (any Diarizer)?,
        capacity: Int
    ) {
        self.stream = stream
        self.transcriber = transcriber
        self.saver = saver
        self.storedAudio = storedAudio
        self.relabeler = stretchDiarizer.map {
            StretchRelabeler(diarizer: $0, stream: stream, database: saver.database)
        }
        self.capacity = max(1, capacity)
        self.labels = SpeakerLabels(stream: stream)
    }

    var queuedCount: Int { queue.count }

    /// Adds a chunk to the queue. Returns as soon as it is queued or left
    /// for the catch-up; waits only when it has no saved audio and the queue is full.
    func submit(_ chunk: AudioChunk) async {
        while queue.count >= capacity {
            if chunk.audioSegmentID != nil {
                counts.deferred += 1
                needsCatchUp = true
                return
            }
            await withCheckedContinuation { roomWaiters.append($0) }
        }
        queue.append(chunk)
        startIfIdle()
    }

    /// Returns once the queue is empty and the catch-up has stopped.
    func waitUntilIdle() async {
        guard isRunning else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    /// Waits for the queue to empty, then labels the open stretch again with
    /// the offline diarizer. The recorder calls this when it stops or pauses.
    func finishStretch() async {
        await waitUntilIdle()
        if let open = stretch {
            stretch = nil
            await relabel(open)
        }
    }

    func startIfIdle() {
        guard !isRunning else { return }
        isRunning = true
        Task { await run() }
    }

    /// Live chunks first; saved audio only when no live chunk is waiting.
    private func run() async {
        while true {
            if !queue.isEmpty {
                let chunk = queue.removeFirst()
                if !roomWaiters.isEmpty {
                    roomWaiters.removeFirst().resume()
                }
                await process(chunk)
            } else if needsCatchUp, storedAudio != nil {
                needsCatchUp = await catchUpOneSegment()
            } else {
                break
            }
        }
        isRunning = false
        let waiters = idleWaiters
        idleWaiters = []
        waiters.forEach { $0.resume() }
    }

    private func process(_ chunk: AudioChunk) async {
        guard chunk.sampleRate == AudioChunk.transcriptionSampleRate else {
            record(failure: "a chunk came at \(chunk.sampleRate) Hz, not 16 kHz")
            return
        }
        await extendStretch(with: chunk)
        do {
            if let id = chunk.audioSegmentID,
                try saver.isTranscribed(
                    audioSegmentID: id,
                    from: chunk.startedAt,
                    to: chunk.endedAt
                )
            {
                return
            }
            try await transcribeAndSave(
                chunk.samples,
                startedAt: chunk.startedAt,
                endedAt: chunk.endedAt,
                audioSegmentID: chunk.audioSegmentID
            )
            counts.transcribed += 1
            counts.lastError = nil
        } catch TranscriptionError.noTextForSound {
            // Trying the same audio again with the same model gives the same
            // result, so leave it pending for `recall transcribe --pending`.
            if let id = chunk.audioSegmentID {
                skippedSegments.insert(id)
            }
        } catch {
            // The saved audio of this chunk stays pending for the catch-up.
            needsCatchUp = needsCatchUp || chunk.audioSegmentID != nil
            record(failure: error.localizedDescription)
        }
    }

    /// Adds the chunk to the open stretch, first closing and relabelling the
    /// stretch if the chunk does not follow on from it.
    private func extendStretch(with chunk: AudioChunk) async {
        guard relabeler != nil else { return }
        if let open = stretch, !open.canTake(chunk) {
            stretch = nil
            await relabel(open)
        }
        var current = stretch ?? SpeechStretch(startedAt: chunk.startedAt)
        current.append(chunk)
        stretch = current
    }

    /// A failed relabel keeps the live names, so it is logged but does not
    /// count as a failed chunk.
    private func relabel(_ finished: SpeechStretch) async {
        guard let relabeler else { return }
        do {
            let turns = try await relabeler.turns(for: finished)
            counts.relabeled += try relabeler.apply(turns, to: finished, labels: &labels)
            counts.relabeledStretches += 1
        } catch {
            let reason = error.localizedDescription
            logger.error(
                "\(self.stream.rawValue, privacy: .public): relabel: \(reason, privacy: .public)"
            )
        }
    }

    func transcribeAndSave(
        _ samples: [Float],
        startedAt: Date,
        endedAt: Date,
        audioSegmentID: Int64?
    ) async throws {
        let heard = try await transcriber.listen(to: samples)
        let records = transcriber.records(
            from: heard,
            stream: stream,
            startedAt: startedAt,
            audioSegmentID: audioSegmentID,
            labels: &labels
        )
        // No text from audio with sound is the engine failing quietly, not
        // silence. Saving nothing leaves the audio segment pending.
        if records.isEmpty && AudioLevel.hasSound(samples) {
            let error = TranscriptionError.noTextForSound(level: AudioLevel.rms(samples))
            counts.emptyWithSound += 1
            counts.lastError = error.localizedDescription
            logger.error(
                "\(self.stream.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            throw error
        }
        try saver.save(
            records,
            stream: stream,
            audioSegmentID: audioSegmentID,
            startedAt: startedAt,
            endedAt: endedAt
        )
    }

    func record(failure: String) {
        logger.error("\(self.stream.rawValue, privacy: .public): \(failure, privacy: .public)")
        counts.failed += 1
        counts.lastError = failure
    }
}
