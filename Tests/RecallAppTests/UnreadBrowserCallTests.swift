import CoreGraphics
import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallApp
@testable import RecallAudio
@testable import RecallKit
@testable import RecallScreen

private final class Source: SystemAudioSource, @unchecked Sendable {
    func permission() -> AudioPermission { .granted }

    func listedApps(session: Int) async throws -> [ListedApp] { listed }

    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {}

    func update(session: Int, filter: SystemAudioFilter) async throws {}

    func stop(session: Int) async {}
}

private struct IgnoringHandler: AudioChunkHandler {
    func handle(_ chunk: AudioChunk) async throws {}
}

private final class Mac: @unchecked Sendable {
    private let lock = NSLock()
    private let start = ContinuousClock.now
    private var seconds = 0
    private var hasHiddenWindow = true

    var now: ContinuousClock.Instant { lock.withLock { start + .seconds(seconds) } }

    func advance(to seconds: Int) { lock.withLock { self.seconds = seconds } }

    func closeHiddenWindow() { lock.withLock { hasHiddenWindow = false } }

    var silence: AudioSilence {
        let frame = CGRect(x: 0, y: 25, width: 1_000, height: 700)
        let call = ScreenWindow(windowID: 1, processID: 10, title: "Call", frame: frame)
        let page = ScreenWindow(windowID: 2, processID: 20, title: "Garden", frame: frame)
        let hidden = ScreenWindow(
            windowID: 3,
            processID: 20,
            title: "",
            frame: frame,
            isOnScreen: false
        )
        let privacy = AudioPrivacySurvey.privacy(
            apps: [
                ScreenApp(processID: 10, bundleID: "com.example.call", name: "Call"),
                ScreenApp(processID: 20, bundleID: "com.apple.Safari", name: "Safari"),
            ],
            windows: [call, page] + (lock.withLock { hasHiddenWindow } ? [hidden] : []),
            reads: BrowserWindowReads(
                addresses: [2: "https://garden.example.com"],
                accessibilityTitles: [2: ["Garden"]]
            ),
            exclusions: .defaults
        )
        return SystemAudioPrivacy.silence(from: privacy)
    }
}

private let listed = [
    ListedApp(processID: 10, bundleID: "com.example.call"),
    ListedApp(processID: 20, bundleID: "com.apple.Safari"),
]

private func words(_ entries: [MenuEntry]) -> [String] {
    entries.compactMap {
        if case .info(let text) = $0 { return text }
        return nil
    }
}

@Test(.timeLimit(.minutes(1)))
func aCallBesideAnUnreadableBrowserWindowWarnsFromStartToEnd() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let mac = Mac()
    let input = SystemAudioInput(
        silencedApps: { mac.silence },
        source: Source(),
        runningApps: { listed },
        now: { mac.now },
        refreshInterval: nil,
        ledger: AudioHoldLedger(now: { mac.now }, write: { _ in })
    )
    let recorder = AudioRecorder(
        context: fixture.context,
        chunkHandler: IgnoringHandler(),
        inputs: [.system: input],
        options: AudioRecorderOptions(streams: [.system]),
        watchesSleep: false
    )
    await recorder.apply(RecordingState(callMode: true))
    try await recorder.start()
    var state = MenuState()
    state.lastTick = .recording
    state.control.callMode = true

    for second in [1, 29, 31, 600, 3_600] {
        mac.advance(to: second)
        await input.refreshFilter()
        let line = "Audio: " + (await recorder.statusLine())
        let start = second < 30 ? "Audio: system recording (" : "Audio: system saving nothing ("
        #expect(line.hasPrefix(start), "after \(second) seconds")
        state.sourceLines = [line]
        #expect(
            words(MenuModel.entries(for: state))
                == ["Recording", "App sound isn’t recorded", "Quit Safari to record it"],
            "after \(second) seconds"
        )
        let settings = SettingsSection.diagnostics.entries(for: state)
        #expect(words(settings).contains { $0.contains("browser completely and keep it closed") })
        #expect(
            !settings.contains {
                if case .button(let button) = $0 { return button.action == .settings(.permissions) }
                return false
            }
        )
    }

    mac.closeHiddenWindow()
    await input.refreshFilter()
    state.sourceLines = ["Audio: " + (await recorder.statusLine())]
    #expect(words(MenuModel.entries(for: state)) == ["Recording Limited"])
    await recorder.stop()
}
