import Foundation
import RecallAudio
import RecallCore
import RecallScreen
import RecallStorage

/// The capture sources the app runs, started together and stopped together,
/// all following the switches in `RecordingControl`.
///
/// The app builds the list with `standard(context:screenText:)`. Audio and
/// the visual record are already in it as placeholders, so the work that
/// builds them changes `AudioRecorder` and `FrameRecorder` in their own
/// modules and never this list.
public actor LiveSources {
    public nonisolated let sources: [any CaptureSource]
    private var observation: RecordingObservation?
    private var failures: [String: String] = [:]
    /// The last piece of work handed to the sources. Every start, stop,
    /// switch change and discard waits for it, so they reach the sources one
    /// at a time and in the order they were asked for.
    private var lastWork: Task<Void, Never>?
    /// The last discard request in `control.json` that was carried out.
    private var handledDiscardRequest: Date?
    private let onDiscard: @Sendable (Date) -> Void

    /// - Parameter onDiscard: Called after a discard request from
    ///   `control.json` was carried out, with the request's time. The app
    ///   writes it to `app-status.json`, so `recall delete` knows.
    public init(
        sources: [any CaptureSource],
        onDiscard: @escaping @Sendable (Date) -> Void = { _ in }
    ) {
        self.sources = sources
        self.onDiscard = onDiscard
    }

    /// Screen text, audio, the visual record and the transcription status
    /// line, in that order. Audio hands every saved chunk to the real
    /// transcription pipeline.
    public static func standard(
        context: CaptureContext,
        screenText: ScreenTextSource
    ) -> [any CaptureSource] {
        let transcription = TranscribingChunkHandler(context: context)
        return [
            screenText,
            AudioRecorder(
                context: context,
                chunkHandler: transcription,
                silencedApps: { [exclusions = context.config.exclusions] in
                    await AudioPrivacySurvey.appsToSilence(exclusions: exclusions)
                },
                watchesSleep: false
            ),
            FrameRecorder(context: context),
            TranscriptionStatusSource(handler: transcription, database: context.database),
        ]
    }

    /// Hands every source the current switches, starts each one, then
    /// follows changes to `control.json` until `stop()`.
    ///
    /// A source that fails to start is remembered in `statusLines()` and the
    /// rest still start, so a missing microphone permission cannot stop
    /// screen text capture.
    public func start(control: RecordingControl) async {
        await inOrder { await self.startNow(control: control) }
    }

    private func startNow(control: RecordingControl) async {
        // Watch first, so a change made while the sources start is not
        // missed. Its follow waits until this start is done.
        observation?.cancel()
        observation = control.observe { [weak self] _ in
            Task { await self?.follow(control) }
        }
        let state = control.currentOrPaused()
        // A request from before this launch has nothing left to drop.
        handledDiscardRequest = state.discardBuffersRequestedAt
        for source in sources {
            await source.apply(state)
            do {
                try await source.start()
                failures[source.name] = nil
            } catch {
                failures[source.name] = "\(error)"
            }
        }
    }

    /// Applies the switches in `control.json`, and carries out a new
    /// discard request. It reads the file when its turn comes, not when the
    /// change was seen, so the newest switches are always applied last.
    func follow(_ control: RecordingControl) async {
        await inOrder {
            let state = control.currentOrPaused()
            await self.applyNow(state)
            await self.discardIfAsked(state)
        }
    }

    private func discardIfAsked(_ state: RecordingState) async {
        guard let request = state.discardBuffersRequestedAt, request != handledDiscardRequest
        else { return }
        handledDiscardRequest = request
        await discardNow()
        onDiscard(request)
    }

    /// Asks every source to drop what it holds in memory. "Delete the last
    /// N minutes" calls this before deleting.
    public func discardBuffered() async {
        await inOrder { await self.discardNow() }
    }

    private func discardNow() async {
        for source in sources {
            await source.discardBuffered()
        }
    }

    /// Hands every source new switches. The app passes the switches from
    /// `control.json` when the lock screen comes or goes.
    public func apply(_ state: RecordingState) async {
        await inOrder { await self.applyNow(state) }
    }

    private func applyNow(_ state: RecordingState) async {
        for source in sources {
            await source.apply(state)
        }
    }

    /// Runs `work` after every piece of work asked for before it.
    ///
    /// An actor lets a second call in while the first one waits on a slow
    /// source, so without this a resume that is still starting the
    /// microphone could land after a newer pause.
    private func inOrder(_ work: @escaping @Sendable () async -> Void) async {
        let previous = lastWork
        let current = Task {
            await previous?.value
            await work()
        }
        lastWork = current
        await current.value
    }

    /// Stops following `control.json` and stops every source, last first.
    public func stop() async {
        await inOrder { await self.stopNow() }
    }

    private func stopNow() async {
        observation?.cancel()
        observation = nil
        for source in sources.reversed() {
            await source.stop()
        }
    }

    /// One "Name: status" line per source, for the menu and `recall status`.
    public func statusLines() async -> [String] {
        var lines: [String] = []
        for source in sources {
            if let failure = failures[source.name] {
                lines.append("\(source.name): failed to start: \(failure)")
            } else {
                lines.append("\(source.name): \(await source.statusLine())")
            }
        }
        return lines
    }
}
