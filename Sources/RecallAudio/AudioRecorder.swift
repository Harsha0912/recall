import Foundation
import RecallCore
import RecallStorage

/// Records the microphone, and system audio while call mode is on.
///
/// Each stream has its own `StreamRecorder`, so the two are never mixed:
/// the microphone is you, system audio is everyone else on a call. Each one
/// cuts its audio into back-to-back chunks of about 30 seconds, skips a
/// chunk only when it is plainly silent, saves every chunk as an encrypted
/// AAC file with a row in `audio_segments`, and hands it to `chunkHandler`
/// for transcription.
///
/// The switches: the microphone records unless `paused` or away (screen
/// locked). System audio records only while `state.recordsSystemAudio`.
/// Pausing stops both and throws away the chunks in progress and those
/// waiting for the handler. Locking the screen, turning call mode off,
/// sleep and quitting save them instead.
public actor AudioRecorder: CaptureSource {
    public nonisolated let name = "Audio"

    private let chunkHandler: any AudioChunkHandler
    private let saver: AudioSegmentSaver
    private let recorders: [StreamRecorder]
    private let watchesSleep: Bool
    private var state = RecordingState()
    private var started = false
    private var asleep = false
    private var queue: ChunkQueue?
    private var sleepObserver: SleepWakeObserver?
    /// Goes up on every start, so a sleep notice meant for an earlier start
    /// cannot switch this one off.
    private var startCount = 0
    /// The streams that were on after the last `update()`.
    private var streamsOn: Set<AudioStream> = []
    /// How long quitting waits for the chunk handler to catch up.
    static let quitWait: TimeInterval = 5

    /// - Parameters:
    ///   - silencedApps: The apps system audio must not hear. Without it,
    ///     only the apps on the exclusion list are left out; the app and the
    ///     CLI pass `AudioPrivacySurvey`, which also leaves out a browser
    ///     with a private window or a blocked site.
    ///   - watchesSleep: Save and stop before the Mac sleeps and start again
    ///     on wake. The CLI wants this. The app passes false, because it
    ///     already stops and starts every source around sleep.
    public init(
        context: CaptureContext,
        chunkHandler: (any AudioChunkHandler)? = nil,
        options: AudioRecorderOptions = AudioRecorderOptions(),
        silencedApps: SilencedApps? = nil,
        watchesSleep: Bool = true
    ) {
        let excludedApps = context.config.exclusions.bundleIDs
        let silenced = silencedApps ?? { excludedApps }
        self.init(
            context: context,
            chunkHandler: chunkHandler,
            inputs: [.mic: MicrophoneInput(), .system: SystemAudioInput(silencedApps: silenced)],
            options: options,
            watchesSleep: watchesSleep
        )
    }

    /// Tests pass fake inputs, short retry waits and their own work folder.
    init(
        context: CaptureContext,
        chunkHandler: (any AudioChunkHandler)?,
        inputs: [AudioStream: any AudioInput],
        options: AudioRecorderOptions,
        timing: RetryTiming = .standard,
        workFolder: URL? = nil,
        watchesSleep: Bool = true
    ) {
        let saver = AudioSegmentSaver(
            database: context.database,
            mediaFiles: context.mediaFiles,
            workFolder: workFolder
                ?? AudioSegmentSaver.defaultWorkFolder(for: context.dataDirectory)
        )
        self.saver = saver
        self.chunkHandler = chunkHandler ?? TranscribingChunkHandler(context: context)
        self.watchesSleep = watchesSleep
        recorders = AudioStream.allCases.compactMap { stream in
            guard options.streams.contains(stream), let input = inputs[stream] else { return nil }
            return StreamRecorder(
                input: input,
                saver: saver,
                chunker: AudioChunker(stream: stream, rules: options.rules),
                timing: timing
            )
        }
    }

    public func start() async throws {
        saver.removeLeftovers()
        queue = ChunkQueue(handler: chunkHandler)
        started = true
        // A start always means awake. The wake notice may have come while
        // stopped, when nobody was listening.
        asleep = false
        startCount += 1
        if watchesSleep {
            let current = startCount
            sleepObserver = SleepWakeObserver(
                onSleep: { [weak self] in Task { await self?.setAsleep(true, start: current) } },
                onWake: { [weak self] in Task { await self?.setAsleep(false, start: current) } }
            )
        }
        await update()
    }

    /// Saves the chunks in progress and stops. The chunk handler gets up to
    /// `quitWait` seconds to transcribe them and finish its stretches;
    /// `waitForChunkHandler()` waits for all of it.
    public func stop() async {
        started = false
        sleepObserver = nil
        await update()
        queue?.finish()
        await queue?.waitUntilDone(atMost: Self.quitWait)
    }

    /// Waits until the chunk handler has had every saved chunk. Call it
    /// after `stop()`. The CLI and tests use it; the app does not wait.
    public func waitForChunkHandler() async {
        await queue?.waitUntilDone()
    }

    /// Forgets all audio held in memory: the chunks in progress, the chunks
    /// still waiting for the chunk handler, and what the handler holds (its
    /// queue and open stretches). Recording goes on with fresh chunks.
    /// "Delete the last N minutes" calls it first, so the deleted minutes
    /// cannot come back as a clip or a transcript.
    public func discardBuffered() async {
        queue?.discardWaiting()
        for recorder in recorders {
            await recorder.discardOpenChunk()
        }
        await chunkHandler.discardBuffered()
    }

    /// True while some recorded audio is in memory and not yet saved.
    public func isHoldingAudio() async -> Bool {
        for recorder in recorders where await recorder.isHoldingAudio {
            return true
        }
        return false
    }

    public func apply(_ state: RecordingState) async {
        self.state = state
        await update()
    }

    /// For example "mic recording, system off, 3 clips saved".
    public func statusLine() async -> String {
        var parts: [String] = []
        var saved = 0
        for recorder in recorders {
            let status = started && asleep ? "off (Mac asleep)" : await recorder.status()
            parts.append("\(recorder.stream.rawValue) \(status)")
            saved += await recorder.savedCount
        }
        parts.append(saved == 1 ? "1 clip saved" : "\(saved) clips saved")
        return parts.joined(separator: ", ")
    }

    private func setAsleep(_ asleep: Bool, start: Int) async {
        guard start == startCount, started else { return }
        self.asleep = asleep
        await update()
    }

    /// Turns each stream on or off to match the switches. When a stream
    /// turns off (stop, pause, call mode off, sleep), the chunk handler is
    /// asked to finish its stretches after the last chunk.
    private func update() async {
        let active = started && !asleep
        var nowOn: Set<AudioStream> = []
        for recorder in recorders {
            let wanted =
                recorder.stream == .mic ? !state.isStopped : state.recordsSystemAudio
            if active, wanted, let queue {
                await recorder.turnOn(sendingTo: queue)
                nowOn.insert(recorder.stream)
            } else {
                await recorder.turnOff(keepingOpenChunk: !state.paused)
            }
        }
        if state.paused, let queue {
            saver.delete(segmentIDs: await queue.dropWaiting())
        }
        if !streamsOn.subtracting(nowOn).isEmpty {
            queue?.finishStretches()
        }
        streamsOn = nowOn
    }
}
