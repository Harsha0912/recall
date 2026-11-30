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
/// either way. Speaker relabelling of finished stretches is in
/// StreamWorker+Stretch.swift.
actor StreamWorker {
    let stream: AudioStream
    let transcriber: ChunkTranscriber
    let saver: TranscriptSaver
    let storedAudio: (any StoredAudioReader)?
    let relabeler: StretchRelabeler?
    private let capacity: Int

    var labels: SpeakerLabels
    private var queue: [AudioChunk] = []
    private var roomWaiters: [CheckedContinuation<Void, Never>] = []
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var isRunning = false
    var stretch: SpeechStretch?
    /// Saved audio of this stream may still need transcribing. True at
    /// start, so audio left over from the last run is picked up too.
    var needsCatchUp = true
    /// Saved segments the catch-up should not try again this session (the
    /// file could not be read, or the engine heard nothing in audio with
    /// sound). They stay pending in the database, so the next launch or
    /// `recall transcribe --pending` tries them again.
    var skippedSegments: Set<Int64> = []
    /// Saved segments left on disk for the catch-up because the queue was
    /// full. Pause drops them like the queued chunks.
    var deferredSegments: Set<Int64> = []
    /// The segment being transcribed right now, from the queue or the
    /// catch-up. A pause lets it finish.
    var segmentInProgress: Int64?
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
            if let id = chunk.audioSegmentID {
                counts.deferred += 1
                deferredSegments.insert(id)
                needsCatchUp = true
                return
            }
            await withCheckedContinuation { roomWaiters.append($0) }
        }
        queue.append(chunk)
        startIfIdle()
    }

    /// Drops the queued chunks and the segments left for the catch-up, and
    /// returns their audio segment IDs. The catch-up skips them from now
    /// on, even if deleting them fails.
    func dropWaiting() -> [Int64] {
        var dropped = Set(queue.compactMap(\.audioSegmentID)).union(deferredSegments)
        if let segmentInProgress {
            dropped.remove(segmentInProgress)
        }
        deferredSegments = []
        skippedSegments.formUnion(dropped)
        dropQueue()
        return dropped.sorted()
    }

    /// Empties the queue and lets every caller waiting for room go on.
    func dropQueue() {
        queue.removeAll()
        let waiters = roomWaiters
        roomWaiters = []
        waiters.forEach { $0.resume() }
    }

    /// Returns once the queue is empty and the catch-up has stopped.
    func waitUntilIdle() async {
        guard isRunning else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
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
                segmentInProgress = chunk.audioSegmentID
                await process(chunk)
                segmentInProgress = nil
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
