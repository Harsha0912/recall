import Foundation
import OSLog
import RecallCore
import RecallStorage

actor StreamWorker {
    let stream: AudioStream
    let transcriber: ChunkTranscriber
    let saver: TranscriptSaver
    let storedAudio: (any StoredAudioReader)?
    let relabeler: StretchRelabeler?
    private let capacity: Int
    let modelRetry: ModelRetry
    let now: @Sendable () -> Date

    var stretchGeneration = 0
    var labels: SpeakerLabels
    var fileRows: TranscribedRows?
    var earlyTranscripts: [AudioSegment.Identity: TranscribedRows] = [:]
    let heardWords: HeardWords
    let wait: @Sendable (TimeInterval) async -> Void
    var droppable: [AudioSegment.Identity: AudioSegment] = [:]
    var droppedLate: Set<AudioSegment.Identity> = []
    var modelFailure: TranscriptionError?
    var stoppedWaitingFor: Set<AudioSegment.Identity> = []
    private var queue: [AudioChunk] = []
    private var roomWaiters: [CheckedContinuation<Void, Never>] = []
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var isRunning = false
    var stretch: SpeechStretch?
    var needsCatchUp = true
    var needsSettledCatchUp = false
    var skippedSegments: Set<AudioSegment.Identity> = []
    var deferredSegments: Set<AudioSegment.Identity> = []
    var segmentInProgress: AudioSegment.Identity?
    let logger = Logger(subsystem: "io.github.harsha0912.recall", category: "transcription")
    var counts = TranscriptionCounts()
    private var currentFailure: (segment: AudioSegment.Identity?, reason: String)?

    var statusCounts: TranscriptionCounts {
        var snapshot = counts
        snapshot.lastError = currentFailure?.reason
        return snapshot
    }

    func recovered(_ segment: AudioSegment.Identity) {
        if currentFailure?.segment == segment { currentFailure = nil }
    }

    init(
        stream: AudioStream,
        transcriber: ChunkTranscriber,
        saver: TranscriptSaver,
        storedAudio: (any StoredAudioReader)?,
        stretchDiarizer: (any Diarizer)?,
        capacity: Int,
        heardWords: HeardWords,
        wait: @escaping @Sendable (TimeInterval) async -> Void,
        modelRetry: ModelRetry,
        now: @escaping @Sendable () -> Date
    ) {
        self.stream = stream
        self.transcriber = transcriber
        self.saver = saver
        self.storedAudio = storedAudio
        self.relabeler = stretchDiarizer.map {
            StretchRelabeler(diarizer: $0, stream: stream, database: saver.database)
        }
        self.capacity = max(1, capacity)
        self.heardWords = heardWords
        self.wait = wait
        self.modelRetry = modelRetry
        self.now = now
        self.labels = SpeakerLabels(stream: stream)
    }

    var queuedCount: Int { queue.count }
    var queuedClips: [AudioSegment.Identity] { queue.compactMap(\.audioSegment?.identity) }

    func collectFileRows() {
        fileRows = TranscribedRows()
    }

    func submit(_ chunk: AudioChunk) async {
        while queue.count >= capacity {
            if let identity = chunk.audioSegment?.identity {
                counts.deferred += 1
                deferredSegments.insert(identity)
                needsCatchUp = true
                return
            }
            await withCheckedContinuation { roomWaiters.append($0) }
        }
        queue.append(chunk)
        startIfIdle()
    }

    func dropWaiting(_ speech: PausedSpeech) -> [AudioSegment] {
        var clips = queue.compactMap(\.audioSegment) + droppable.values
        do {
            clips += try saver.database.transcripts.pendingAudioSegments(
                stream: stream,
                startedFrom: speech.start.addingTimeInterval(-Self.longestClip),
                to: speech.end
            )
        } catch {
            record(failure: error.localizedDescription)
        }
        clips += speech.saved.filter {
            $0.stream == stream && speech.includes($0) && !hasWords($0)
        }
        var dropped: [AudioSegment.Identity: AudioSegment] = [:]
        for clip in clips where speech.includes(clip) {
            guard let identity = clip.identity,
                identity != segmentInProgress || droppable[identity] != nil
            else { continue }
            dropped[identity] = clip
        }
        droppedLate.formUnion(dropped.keys.filter { droppable[$0] != nil })
        deferredSegments.subtract(dropped.keys)
        skippedSegments.formUnion(dropped.keys)
        dropQueue()
        if !modelRetry.isWaitingForTheModel { catchUp() }
        return Array(dropped.values)
    }

    private func hasWords(_ clip: AudioSegment) -> Bool {
        guard let id = clip.id else { return false }
        return
            (try? saver.isTranscribed(
                audioSegmentID: id,
                from: .distantPast,
                to: .distantFuture
            )) ?? false
    }

    func dropQueue() {
        queue.removeAll()
        let waiters = roomWaiters
        roomWaiters = []
        waiters.forEach { $0.resume() }
    }

    func waitUntilIdle() async {
        guard isRunning else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    func startIfIdle() {
        guard !isRunning else { return }
        isRunning = true
        Task { await run() }
    }

    private func run() async {
        while true {
            if !queue.isEmpty {
                let chunk = queue.removeFirst()
                if !roomWaiters.isEmpty {
                    roomWaiters.removeFirst().resume()
                }
                segmentInProgress = chunk.audioSegment?.identity
                await process(chunk)
                segmentInProgress = nil
            } else if needsCatchUp, storedAudio != nil {
                needsCatchUp = false
                if await catchUpOneSegment() { needsCatchUp = true }
            } else if needsSettledCatchUp, storedAudio != nil {
                needsSettledCatchUp = await catchUpOneSegment(settledOnly: true)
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
        let generation = stretchGeneration
        let finished = extendStretch(with: chunk)
        let savesWordsFirst = chunk.audioSegment != nil
        if let finished, !savesWordsFirst { await relabel(finished, generation: generation) }
        do {
            if try await transcribeWaitingClips(before: chunk) { await transcribe(chunk) }
        } catch {
            needsCatchUp = true
            record(failure: error.localizedDescription)
        }
        if let own = chunk.audioSegment?.identity, droppedLate.remove(own) != nil {
            leaveOutOfStretch(own)
        }
        if let finished, savesWordsFirst { await relabel(finished, generation: generation) }
    }

    private func transcribe(_ chunk: AudioChunk) async {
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
            let saved = try await transcribeAndSave(
                chunk.samples,
                startedAt: chunk.startedAt,
                endedAt: chunk.endedAt,
                audioSegment: chunk.audioSegment
            )
            stretch?.transcripts.include(saved)
            fileRows?.include(saved)
            counts.transcribed += 1
            counts.lastError = nil
            currentFailure = nil
        } catch is TranscriptSaver.SourceChanged {
            needsCatchUp = true
        } catch TranscriptionError.noTextForSound {
            if let identity = chunk.audioSegment?.identity {
                skippedSegments.insert(identity)
            }
        } catch {
            needsCatchUp = needsCatchUp || chunk.audioSegmentID != nil
            record(failure: error.localizedDescription)
        }
    }

    func transcribeAndSave(
        _ samples: [Float],
        startedAt: Date,
        endedAt: Date,
        audioSegment: AudioSegment?
    ) async throws -> [TranscriptRecord] {
        let deletes = heardWords.deletes(of: stream)
        if let audioSegment, let own = audioSegment.identity {
            droppable[own] = audioSegment
            defer { droppable[own] = nil }
            try await transcriber.prepare()
            guard !droppedLate.contains(own) else {
                modelRetry.modelLoaded()
                throw TranscriptSaver.SourceChanged()
            }
        }
        let heard = try await transcriber.listen(to: samples)
        modelRetry.modelLoaded()
        let lines = transcriber.lines(from: heard, stream: stream, startedAt: startedAt)
        let clip = heardWords.hear(
            lines,
            stream: stream,
            source: audioSegment?.identity,
            deletesBefore: deletes
        )
        if let audioSegment, let own = audioSegment.identity {
            try await hearOtherSide(of: lines, from: audioSegment)
            if droppedLate.contains(own) {
                keepCue(of: clip, lines: lines, spoken: lines.last?.words)
                throw TranscriptSaver.SourceChanged()
            }
        }
        let around = try linesAround(lines, besides: clip, saved: audioSegment != nil)
        let priorLabels = labels
        var spoken: TranscriptRedactor.Spoken?
        let records = transcriber.records(
            from: heard,
            stream: stream,
            startedAt: startedAt,
            audioEnd: endedAt,
            audioSegmentID: audioSegment?.id,
            labels: &labels,
            previous: &spoken,
            around: around,
            wordsMayBeMissing: audioSegment != nil
        )
        heardWords.replace(
            clip,
            with: zip(lines, records).map { line, record in
                SpokenLine(
                    stream: stream,
                    startedAt: line.startedAt,
                    words: TranscriptRedactor.Spoken(
                        redactedText: record.text,
                        endedAt: line.words.endedAt
                    )
                )
            }
        )
        if records.isEmpty {
            let level =
                audioSegment == nil ? AudioLevel.rms(samples) : AudioLevel.recordedLevel(samples)
            if level > AudioLevel.soundThreshold {
                try saver.requireSource(audioSegment)
                let error = TranscriptionError.noTextForSound(level: level)
                counts.emptyWithSound += 1
                counts.lastError = error.localizedDescription
                logger.error(
                    "\(self.stream.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
                throw error
            }
        }
        do {
            return try saver.saveReturningRows(
                records,
                stream: stream,
                audioSegment: audioSegment,
                startedAt: startedAt,
                endedAt: endedAt
            )
        } catch let error as TranscriptSaver.SourceChanged {
            labels = priorLabels
            keepCue(of: clip, lines: lines, spoken: spoken)
            throw error
        }
    }

    private func keepCue(of clip: UUID, lines: [SpokenLine], spoken: TranscriptRedactor.Spoken?) {
        let cue = transcriber.redactor.maskingCue(from: spoken)
        heardWords.replace(
            clip,
            with: lines.suffix(1).compactMap { line in
                cue.map { SpokenLine(stream: stream, startedAt: line.startedAt, words: $0) }
            }
        )
    }

    func recordOnce(failure: String, segment: AudioSegment.Identity?) {
        guard let segment, currentFailure?.segment == segment else {
            record(failure: failure, segment: segment)
            return
        }
        currentFailure = (segment, failure)
        counts.lastError = failure
    }

    func record(failure: String, segment: AudioSegment.Identity? = nil) {
        currentFailure = (segment ?? segmentInProgress, failure)
        logger.error("\(self.stream.rawValue, privacy: .public): \(failure, privacy: .public)")
        counts.failed += 1
        counts.lastError = failure
    }
}
