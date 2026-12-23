import Foundation
import Testing

@testable import RecallAudio

private final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    func add(_ line: String) {
        lock.withLock { stored.append(line) }
    }

    var all: [String] { lock.withLock { stored } }
}

private let unreadChrome = AudioSilence(
    bundleIDs: [],
    everything: true,
    reason: "a Google Chrome window that could not be read",
    details: [
        "Google Chrome: 1 window in doubt (not on screen, minimized unknown, layer 0, "
            + "normal size, Accessibility did not list it)"
    ]
)

@Test func theSurveyLogsOneLinePerChangeWithTheWindowFacts() async throws {
    let survey = FakeSurvey(AudioSilence(bundleIDs: []))
    let source = FakeSystemAudioSource(apps: [ListedApp(processID: 10, bundleID: "com.example.a")])
    let timer = TestTimer()
    let log = LogLines()
    let input = SystemAudioInput(
        silencedApps: { await survey.answer() },
        source: source,
        runningApps: { source.listed },
        refreshInterval: nil,
        deadline: SurveyDeadline(sleep: { _ in await timer.wait() }),
        sourceDeadline: .anHour,
        filterDeadline: .anHour,
        logSurvey: { log.add($0) }
    )

    try await input.start(onSamples: { _ in }, onStop: { _ in })
    await input.refreshFilter()
    survey.set(unreadChrome)
    await input.refreshFilter()
    await input.refreshFilter()
    let details = input.statusDetails()
    survey.set(AudioSilence(bundleIDs: []))
    await input.refreshFilter()
    await input.stop()
    timer.releaseAll()

    #expect(
        log.all == [
            "system audio survey: nothing silenced",
            "system audio survey: silenced: a Google Chrome window that could not be read; "
                + "Google Chrome: 1 window in doubt (not on screen, minimized unknown, layer 0, "
                + "normal size, Accessibility did not list it)",
            "system audio survey: nothing silenced",
        ]
    )
    let shown = details.filter { !$0.hasPrefix("system audio surveys:") }
    #expect(Array(shown.dropLast()) == unreadChrome.details)
    #expect(
        shown.last?.hasPrefix(
            "system audio hold: 0.0 s received, 0.0 s held, 0.0 s released, none dropped"
        ) == true
    )
    #expect(input.statusDetails().isEmpty)
}
