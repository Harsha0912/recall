import Foundation
import RecallCore
import RecallStorage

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
    private var startCount = 0
    private var streamsOn: Set<AudioStream> = []
    static let quitWait: TimeInterval = 5

    public init(
        context: CaptureContext,
        chunkHandler: (any AudioChunkHandler)? = nil,
        options: AudioRecorderOptions = AudioRecorderOptions(),
        silencedApps: SilencedApps? = nil,
        windowEvents: (any WindowEventWatch)? = nil,
        watchesSleep: Bool = true,
        speechCheck: (any SpeechCheck)? = nil,
        reportsStreamCounts: Bool = false,
        isAway: @escaping @Sendable () -> Bool = { false }
    ) {
        let excludedApps = context.config.exclusions.bundleIDs
        let silenced = silencedApps ?? { AudioSilence(bundleIDs: excludedApps) }
        self.init(
            context: context,
            chunkHandler: chunkHandler,
            inputs: [
                .mic: MicrophoneInput(isAway: isAway),
                .system: SystemAudioInput(
                    silencedApps: silenced,
                    source: ScreenCaptureAudioSource(reportsDelivery: reportsStreamCounts),
                    windowEvents: windowEvents,
                    outputWatch: CoreAudioOutputWatch(),
                    reportsSurveyCounts: reportsStreamCounts
                ),
            ],
            options: options,
            watchesSleep: watchesSleep,
            speechCheck: speechCheck,
            reportsStreamCounts: reportsStreamCounts,
            isAway: isAway
        )
    }

    init(
        context: CaptureContext,
        chunkHandler: (any AudioChunkHandler)?,
        inputs: [AudioStream: any AudioInput],
        options: AudioRecorderOptions,
        timing: RetryTiming = .standard,
        workFolder: URL? = nil,
        watchesSleep: Bool = true,
        speechCheck: (any SpeechCheck)? = nil,
        reportsStreamCounts: Bool = false,
        replayCut: ReplayCutRules = .standard,
        isAway: @escaping @Sendable () -> Bool = { false },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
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
                chunker: AudioChunker(stream: stream, rules: options.rules, replayCut: replayCut),
                timing: timing,
                speechCheck: speechCheck,
                reportsStreamCounts: reportsStreamCounts,
                isAway: isAway,
                now: now
            )
        }
    }

    public nonisolated var lastSavedMicrophoneEnd: Date? { saver.lastMicEnd }

    public func start() async throws {
        saver.removeLeftovers()
        queue = ChunkQueue(handler: chunkHandler)
        started = true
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

    public func stop() async {
        started = false
        sleepObserver = nil
        await update()
        queue?.finish()
        await queue?.waitUntilDone(atMost: Self.quitWait)
    }

    public func waitForChunkHandler() async {
        await queue?.waitUntilDone()
    }

    public func discardBuffered() async {
        queue?.discardWaiting()
        for recorder in recorders {
            await recorder.discardOpenChunk()
        }
        await chunkHandler.discardBuffered()
        saver.forgetMicEnd()
    }

    @discardableResult
    public func saveSpeechAtNextPause(heardBy cutoff: Date) async -> Bool {
        guard started, !asleep, !state.isStopped else { return false }
        var asked = false
        for recorder in recorders where await recorder.cutOpenChunkAtNextPause(heardBy: cutoff) {
            asked = true
        }
        return asked
    }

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

    public func statusDetails() async -> [String] {
        guard !(started && asleep) else { return [] }
        var details: [String] = []
        for recorder in recorders {
            details += await recorder.statusDetails()
        }
        return details
    }

    public func statusLine() async -> String {
        var parts: [String] = []
        var saved = 0
        var skipped = 0
        for recorder in recorders {
            let status = started && asleep ? "off (Mac asleep)" : await recorder.status()
            parts.append("\(recorder.stream.rawValue) \(status)")
            saved += await recorder.savedCount
            skipped += await recorder.skippedWithoutSpeech
        }
        parts.append(saved == 1 ? "1 clip saved" : "\(saved) clips saved")
        if skipped > 0 {
            parts.append("\(skipped) without speech not saved")
        }
        return parts.joined(separator: ", ")
    }

    private func setAsleep(_ asleep: Bool, start: Int) async {
        guard start == startCount, started else { return }
        self.asleep = asleep
        await update()
    }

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
            saver.delete(segments: await queue.dropWaiting())
            saver.forgetMicEnd()
        }
        if !streamsOn.subtracting(nowOn).isEmpty {
            queue?.finishStretches()
        }
        streamsOn = nowOn
    }
}
