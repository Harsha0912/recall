import Foundation
import RecallAudio
import RecallCore
import RecallScreen
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallKit

private actor RecordingSource: CaptureSource {
    nonisolated let name: String
    private let failsToStart: Bool
    private(set) var calls: [String] = []

    init(name: String, failsToStart: Bool = false) {
        self.name = name
        self.failsToStart = failsToStart
    }

    func start() async throws {
        calls.append("start")
        if failsToStart {
            throw CocoaError(.featureUnsupported)
        }
    }

    func stop() async { calls.append("stop") }
    func apply(_ state: RecordingState) async {
        calls.append(state.paused ? "paused" : "recording")
    }
    func statusLine() async -> String { "fine" }
    func discardBuffered() async { calls.append("discard") }
}

@Test func sourcesGetTheSwitchesThenStartAndFollowChanges() async throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    try control.update { $0.paused = true }
    let source = RecordingSource(name: "Fake")
    let live = LiveSources(sources: [source])

    await live.start(control: control)
    try control.update { $0.paused = false }
    try await waitFor { await source.calls.count >= 3 }
    await live.stop()

    #expect(await source.calls == ["paused", "start", "recording", "stop"])
}

@Test func oneSourceFailingToStartDoesNotStopTheOthers() async {
    let broken = RecordingSource(name: "Broken", failsToStart: true)
    let fine = RecordingSource(name: "Fine")
    let live = LiveSources(sources: [broken, fine])

    await live.start(control: RecordingControl(dataDirectory: temporaryFolder()))
    let lines = await live.statusLines()
    await live.stop()

    #expect(await fine.calls.contains("start"))
    #expect(lines[0].hasPrefix("Broken: failed to start"))
    #expect(lines[1] == "Fine: fine")
}

@Test func theStandardListHasScreenTextAudioAndTheVisualRecord() throws {
    let folder = temporaryFolder()
    let keys = InMemoryKeyStore()
    let database = try RecallDatabase.open(in: folder, keyStore: keys)
    let context = CaptureContext(
        config: RecallConfig(dataDirectory: folder),
        hardware: .light,
        database: database,
        mediaFiles: LazyMediaFiles {
            try EncryptedFileStore(
                dataDirectory: folder,
                key: DatabaseKey.random(),
                playbackFolder: folder.appendingPathComponent("playback")
            )
        }
    )
    let screen = ScreenTextSource(
        pipeline: CapturePipeline(
            provider: FakeSnapshotProvider([]),
            store: database.moments,
            exclusions: .defaults
        ),
        interval: 2
    )

    let standard = LiveSources.standard(context: context, screenText: screen)
    let started = LiveSources(sources: standard).sources.map(\.name)

    #expect(standard.map(\.name) == ["Screen text", "Audio", "Visual record", "Transcription"])
    #expect(started == ["Screen text", "Audio", "Visual record"])
}

@Test func onlyTheRealAppTakesExtraScreenshots() {
    let normal = URL(fileURLWithPath: "/Users/someone/Recall")
    func takes(
        _ folder: URL,
        marked: Bool = false,
        _ environment: [String: String] = [:],
        macOS: Int = 27
    ) -> Bool {
        LiveSources.timesExtraScreenshots(
            in: folder,
            normalFolder: normal,
            marked: marked,
            environment: environment,
            macOS: macOS
        )
    }
    #expect(takes(normal))
    #expect(!takes(URL(fileURLWithPath: "/tmp/recall-throwaway-copy")))
    #expect(!takes(normal, marked: true))
    #expect(!takes(normal, ["RECALL_TEST_HOOKS": "1"]))
    #expect(!takes(normal, macOS: 26))
}

@Test func screenTextSkipsCapturingWhilePaused() async throws {
    let (pipeline, store) = try makePipeline([makeSnapshot("first"), makeSnapshot("second")])
    let source = ScreenTextSource(pipeline: pipeline, interval: 60, isTrusted: { true })

    await source.apply(RecordingState(paused: true))
    let whilePaused = await source.tick()
    await source.apply(RecordingState())
    let afterResume = await source.tick()

    guard case .paused = whilePaused else {
        Issue.record("expected paused, got \(whilePaused)")
        return
    }
    guard case .captured(.saved, let count) = afterResume else {
        Issue.record("expected a save, got \(afterResume)")
        return
    }
    #expect(count == 1)
    #expect(try store.count() == 1)
    #expect(await source.statusLine() == "recording, 1 moments")
}

@Test func screenTextWaitsForAccessibility() async throws {
    let (pipeline, store) = try makePipeline([makeSnapshot("first")])
    let source = ScreenTextSource(pipeline: pipeline, interval: 60, isTrusted: { false })

    guard case .needsPermission = await source.tick() else {
        Issue.record("expected needsPermission")
        return
    }
    #expect(try store.count() == 0)
}

@Test func screenTextRestsOnlyWhenNothingChangesAndNobodyTouchesTheMac() {
    let unchanged = ScreenTextSource.Report.captured(.unchanged, momentCount: 3)
    let wait = ScreenTextSource.wait(after:interval:idleFor:)

    #expect(wait(unchanged, 2, 31) == ScreenTextSource.restingInterval)
    #expect(wait(unchanged, 2, 5) == 2)
    #expect(wait(.captured(.nothingOnScreen, momentCount: 3), 2, 600) == 2)
    #expect(wait(.paused, 2, 600) == 2)
    #expect(wait(unchanged, 20, 600) == 20)
}
