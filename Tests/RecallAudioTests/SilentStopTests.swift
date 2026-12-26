import Foundation
import Testing
import os

@testable import RecallAudio

private func forever() async { try? await Task.sleep(for: .seconds(86_400)) }

private final class StoppingSource: SystemAudioSource {
    private let answers: Bool

    init(answers: Bool) { self.answers = answers }

    func permission() -> AudioPermission { .granted }

    func listedApps(session: Int) async throws -> [ListedApp] { [] }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {}

    func update(session: Int, filter: SystemAudioFilter) async throws {}

    func stop(session: Int) async {
        if !answers { await forever() }
    }
}

@Suite(.timeLimit(.minutes(5))) struct SilentStopTests {
    private let logged = OSAllocatedUnfairLock<[String]>(initialState: [])

    private func input(stopAnswers: Bool, timeEnds: Bool) -> SystemAudioInput {
        SystemAudioInput(
            silencedApps: { AudioSilence(bundleIDs: []) },
            source: StoppingSource(answers: stopAnswers),
            sourceDeadline: SurveyDeadline(sleep: { _ in if !timeEnds { await forever() } }),
            ledger: AudioHoldLedger(write: { _ in }),
            logSurvey: { _ in },
            logStop: { [logged] line in logged.withLock { $0.append(line) } },
            ownApp: nil,
            previews: PreviewAudioGate()
        )
    }

    @Test func aStopThatMacOSNeverAnswersIsLogged() async {
        await input(stopAnswers: false, timeEnds: true).stop()
        #expect(
            logged.withLock { $0 } == ["gave up waiting for the system audio stream to stop"]
        )
    }

    @Test func aStopThatIsAnsweredIsNotLogged() async {
        await input(stopAnswers: true, timeEnds: false).stop()
        #expect(logged.withLock { $0 }.isEmpty)
    }

    @Test(arguments: [true, false])
    func aSecondStreamThatDoesNotStopIsLogged(answers: Bool) async {
        let input = input(stopAnswers: true, timeEnds: !answers)
        await input.waitForSpare(Task { if !answers { await forever() } })
        #expect(
            logged.withLock { $0 }
                == (answers
                    ? [] : ["gave up waiting for a replaced or second sound stream to stop"])
        )
    }
}
