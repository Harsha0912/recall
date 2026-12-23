import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

private final class RefusingFilterSource: SystemAudioSource, @unchecked Sendable {
    let base: FakeSystemAudioSource
    private let lock = NSLock()
    private var refusing = false
    private var refusals = 0

    init(_ base: FakeSystemAudioSource) {
        self.base = base
    }

    var refused: Int { lock.withLock { refusals } }

    func refuse() {
        lock.withLock { refusing = true }
    }

    func permission() -> AudioPermission { .granted }

    func listedApps(session: Int) async throws -> [ListedApp] {
        try await base.listedApps(session: session)
    }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        try await base.start(session: session, filter: filter, onSamples: onSamples, onStop: onStop)
    }

    func update(session: Int, filter: SystemAudioFilter) async throws {
        let refuses = lock.withLock {
            if refusing { refusals += 1 }
            return refusing
        }
        if refuses { throw CocoaError(.featureUnsupported) }
        try await base.update(session: session, filter: filter)
    }

    func stop(session: Int) async {
        await base.stop(session: session)
    }

    func leavesOut(_ app: ListedApp, session: Int) -> Bool {
        base.leavesOut(app, session: session)
    }
}

@Test func aFailedFilterUpdateWithdrawsThePromiseToKeepRecordingSystemAudio() async throws {
    let recall = ListedApp(processID: 40, bundleID: "com.example.recall")
    let call = ListedApp(processID: 41, bundleID: "com.example.call")
    let origin = Date(timeIntervalSince1970: 900)
    let clock = TestClock(origin)
    let gate = PreviewAudioGate(clock: { clock.instant })
    let fake = FakeSystemAudioSource(apps: [call, recall], heard: { clock.heard(at: $0) })
    let source = RefusingFilterSource(fake)
    let survey = FakeSurvey(AudioSilence(bundleIDs: []))
    let input = SystemAudioInput(
        silencedApps: { await survey.answer() },
        source: source,
        runningApps: { fake.listed },
        now: { clock.instant },
        refreshInterval: nil,
        deadline: SurveyDeadline(timeout: .seconds(3_600)),
        sourceDeadline: SurveyDeadline(timeout: .seconds(3_600)),
        filterDeadline: SurveyDeadline(timeout: .seconds(3_600)),
        ledger: AudioHoldLedger(now: { clock.instant }, write: { _ in }),
        ownApp: recall,
        previews: gate
    )
    try await input.start(onSamples: { _ in }, onStop: { _ in })
    #expect(gate.plan(recording: [.system]).pausing == [.mic])

    source.refuse()
    survey.set(AudioSilence(bundleIDs: [call.bundleID]))
    clock.set(origin + 3)
    await input.refreshFilter()

    #expect(source.refused == 1)
    clock.set(origin + 10)
    #expect(gate.plan(recording: [.system]).pausing == [.mic, .system])
    await input.stop()
}
