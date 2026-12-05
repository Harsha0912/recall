import Foundation
import RecallAudio
import RecallCore
import RecallScreen
import RecallStorage

public actor LiveSources {
    public nonisolated let sources: [any CaptureSource]
    private var observation: RecordingObservation?
    private var failures: [String: String] = [:]
    private var lastWork: Task<Void, Never>?
    private var handledDiscardRequest: Date?
    private let onDiscard: @Sendable (Date) -> Void

    public init(
        sources: [any CaptureSource],
        onDiscard: @escaping @Sendable (Date) -> Void = { _ in }
    ) {
        self.sources = sources
        self.onDiscard = onDiscard
    }

    public static func standard(
        context: CaptureContext,
        screenText: ScreenTextSource,
        isAway: @escaping @Sendable () -> Bool = { false }
    ) -> [any CaptureSource] {
        let transcription = TranscribingChunkHandler(context: context)
        return [
            screenText,
            AudioRecorder(
                context: context,
                chunkHandler: transcription,
                silencedApps: {
                    [exclusions = context.config.exclusions, memory = BrowserAddressMemory()] in
                    await SystemAudioPrivacy.silence(exclusions: exclusions, memory: memory)
                },
                windowEvents: BrowserWindowEvents(),
                watchesSleep: false
            ),
            FrameRecorder(context: context, isAway: isAway),
            TranscriptionStatusSource(handler: transcription, database: context.database),
        ]
    }

    public func start(control: RecordingControl) async {
        await inOrder { await self.startNow(control: control) }
    }

    private func startNow(control: RecordingControl) async {
        observation?.cancel()
        observation = control.observe { [weak self] _ in
            Task { await self?.follow(control) }
        }
        let state = control.currentOrPaused()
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

    public func discardBuffered() async {
        await inOrder { await self.discardNow() }
    }

    private func discardNow() async {
        for source in sources {
            await source.discardBuffered()
        }
    }

    public func apply(_ state: RecordingState) async {
        await inOrder { await self.applyNow(state) }
    }

    private func applyNow(_ state: RecordingState) async {
        for source in sources {
            await source.apply(state)
        }
    }

    private func inOrder(_ work: @escaping @Sendable () async -> Void) async {
        let previous = lastWork
        let current = Task {
            await previous?.value
            await work()
        }
        lastWork = current
        await current.value
    }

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

    public func statusLines() async -> [String] {
        var lines: [String] = []
        for source in sources {
            if let failure = failures[source.name] {
                lines.append("\(source.name): failed to start: \(failure)")
            } else {
                lines.append("\(source.name): \(await source.statusLine())")
                lines += await source.statusDetails().map { "  " + $0 }
            }
        }
        return lines
    }
}
