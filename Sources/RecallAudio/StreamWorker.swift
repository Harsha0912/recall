import Foundation
import RecallCore
import RecallStorage

/// Transcribes the chunks of one stream, one at a time and in order.
///
/// Chunks wait in a short queue. When the queue is full, a chunk whose audio
/// is already saved is not kept in memory: it stays in the database as a
/// pending audio segment, and the worker transcribes it from the saved file
/// once it has caught up. A chunk with no saved audio makes the caller wait
/// for room instead, so nothing is dropped either way.
actor StreamWorker {
    private let stream: AudioStream
    private let transcriber: ChunkTranscriber
    private let saver: TranscriptSaver
    private let storedAudio: (any StoredAudioReader)?
    private let capacity: Int

    private var labels: SpeakerLabels
    private var queue: [AudioChunk] = []
    private var roomWaiters: [CheckedContinuation<Void, Never>] = []
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var isRunning = false
    /// Saved audio of this stream may still need transcribing. True at
    /// start, so audio left over from the last run is picked up too.
    private var needsCatchUp = true
    /// Saved segments that could not be read this session, so the catch-up
    /// does not try them again and again.
    private var unreadableSegments: Set<Int64> = []
    private(set) var counts = TranscriptionCounts()

    init(
        stream: AudioStream,
        transcriber: ChunkTranscriber,
        saver: TranscriptSaver,
        storedAudio: (any StoredAudioReader)?,
        capacity: Int
    ) {
        self.stream = stream
        self.transcriber = transcriber
        self.saver = saver
        self.storedAudio = storedAudio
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

    /// Starts a catch-up pass over saved audio, if one is not running.
    func catchUp() {
        needsCatchUp = true
        startIfIdle()
    }

    /// Returns once the queue is empty and the catch-up has stopped.
    func waitUntilIdle() async {
        guard isRunning else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    private func startIfIdle() {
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
        } catch {
            // The saved audio of this chunk stays pending for the catch-up.
            needsCatchUp = needsCatchUp || chunk.audioSegmentID != nil
            record(failure: error.localizedDescription)
        }
    }

    /// Transcribes the oldest pending segment of this stream. Returns false
    /// when there is nothing left, or when it should stop for now because the
    /// model or the database failed (the next chunk tries again).
    private func catchUpOneSegment() async -> Bool {
        guard let storedAudio else { return false }
        do {
            let pending = try saver.database.transcripts.pendingAudioSegments(
                stream: stream,
                excluding: unreadableSegments,
                limit: 1
            )
            guard let segment = pending.first, let id = segment.id else { return false }
            let samples: [Float]
            do {
                samples = try storedAudio.samples(of: segment)
            } catch {
                // A missing or damaged file will not get better; skip it.
                unreadableSegments.insert(id)
                record(failure: error.localizedDescription)
                return true
            }
            try await transcribeAndSave(
                samples,
                startedAt: segment.startedAt,
                endedAt: segment.endedAt,
                audioSegmentID: id
            )
            counts.caughtUp += 1
            return true
        } catch {
            record(failure: error.localizedDescription)
            return false
        }
    }

    private func transcribeAndSave(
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
        try saver.save(
            records,
            stream: stream,
            audioSegmentID: audioSegmentID,
            startedAt: startedAt,
            endedAt: endedAt
        )
    }

    private func record(failure: String) {
        counts.failed += 1
        counts.lastError = failure
    }
}
