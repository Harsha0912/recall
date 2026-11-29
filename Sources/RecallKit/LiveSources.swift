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

    public init(sources: [any CaptureSource]) {
        self.sources = sources
    }

    /// Screen text, audio and the visual record, in that order.
    public static func standard(
        context: CaptureContext,
        screenText: ScreenTextSource
    ) -> [any CaptureSource] {
        [screenText, AudioRecorder(context: context), FrameRecorder(context: context)]
    }

    /// Hands every source the current switches, starts each one, then
    /// follows changes to `control.json` until `stop()`.
    ///
    /// A source that fails to start is remembered in `statusLines()` and the
    /// rest still start, so a missing microphone permission cannot stop
    /// screen text capture.
    public func start(control: RecordingControl) async {
        let state = control.currentOrPaused()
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
            Task { await self?.apply(control.currentOrPaused()) }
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
