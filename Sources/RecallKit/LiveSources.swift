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
            AudioRecorder(context: context, chunkHandler: transcription),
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
        // Each change re-reads the file, so two quick changes can never be
        // applied in the wrong order.
        observation = control.observe { [weak self] _ in
            Task { await self?.follow(control.currentOrPaused()) }
        }
    }

    /// Applies new switches, and carries out a new discard request.
    func follow(_ state: RecordingState) async {
        await apply(state)
        guard let request = state.discardBuffersRequestedAt, request != handledDiscardRequest
        else { return }
        handledDiscardRequest = request
        await discardBuffered()
        onDiscard(request)
    }

    /// Asks every source to drop what it holds in memory. "Delete the last
    /// N minutes" calls this before deleting.
    public func discardBuffered() async {
        for source in sources {
            await source.discardBuffered()
        }
    }

    /// Hands every source new switches.
    public func apply(_ state: RecordingState) async {
        for source in sources {
            await source.apply(state)
        }
    }

    /// Stops following `control.json` and stops every source, last first.
    public func stop() async {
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
