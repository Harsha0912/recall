import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit
import Testing

@testable import RecallScreen

private struct NoWatch: BrowserWatchToken {
    func cancel() {}
}

private struct NoBrowsers: BrowserWatchHost {
    let isTrusted = true

    func runningBrowsers() -> [Int32] { [] }

    func observeBrowsers(
        launched: @escaping @Sendable (Int32) -> Void,
        quit: @escaping @Sendable (Int32) -> Void
    ) -> any BrowserWatchToken { NoWatch() }

    func watchWindowsCreated(
        processID: Int32,
        onEvent: @escaping @Sendable () -> Void
    ) -> (any BrowserWatchToken)? { NoWatch() }

    func schedule(
        after delay: Duration,
        _ work: @escaping @Sendable () -> Void
    ) -> any BrowserWatchToken { NoWatch() }
}

private final class DesktopStream: CapturedDisplay, @unchecked Sendable {
    let displayID: UInt32 = 1
    let plan: CaptureFilterPlan
    private let lock = NSLock()
    private var onFrame: (@Sendable (ScreenFrame) -> Void)?
    private let onStop: @Sendable (String) -> Void

    init(
        plan: CaptureFilterPlan,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) {
        self.plan = plan
        self.onFrame = onFrame
        self.onStop = onStop
    }

    func start() async throws {}
    func retire() { lock.withLock { onFrame = nil } }
    func stop() async {}
    func rest(_ resting: Bool) async {}
    func update(_ filter: SCContentFilter) async -> Bool { false }
    func takeTicketDenial() -> Bool { false }
    func steadyCounts() -> SteadyCounts? { nil }

    func send(_ frame: ScreenFrame) { lock.withLock { onFrame }?(frame) }
    func interrupt() { onStop("macOS dropped the capture") }
}

private struct DesktopScreen: SurveyedScreen {
    let plan: CaptureFilterPlan
    let displays = [SurveyedDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 320, height: 192))]
    let opened: @Sendable (DesktopStream) -> Void

    func filter(for displayID: UInt32) -> SCContentFilter? { nil }

    func stream(
        for displayID: UInt32,
        settings: FrameSourceSettings,
        fillTicket: @escaping @Sendable (UInt32) -> FillTicket?,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) throws -> any CapturedDisplay {
        let stream = DesktopStream(plan: plan, onFrame: onFrame, onStop: onStop)
        opened(stream)
        return stream
    }
}

private final class Desktop: @unchecked Sendable {
    static let notes = ScreenApp(processID: 11, bundleID: "test.notes", name: "Notes")
    static let secrets = ScreenApp(processID: 12, bundleID: "test.secrets", name: "Secrets")
    static let window = ScreenWindow(windowID: 101, processID: 11, title: "Groceries")
    static let secretWindow = ScreenWindow(windowID: 102, processID: 12, title: "Vault")
    static let privateWindow = ScreenWindow(
        windowID: 103,
        processID: 11,
        title: "Letter - Private Window"
    )

    private let lock = NSLock()
    private var apps = [Desktop.notes]
    private var windows = [Desktop.window]
    private var opened: [DesktopStream] = []

    var streams: [DesktopStream] { lock.withLock { opened } }

    func open(_ window: ScreenWindow, of app: ScreenApp? = nil) {
        lock.withLock {
            if let app { apps.append(app) }
            windows.append(window)
        }
    }

    func source() -> ScreenCaptureFrameSource {
        ScreenCaptureFrameSource(
            deadline: CaptureDeadline(),
            system: CaptureSystem(
                isAllowed: { true },
                survey: { survey, _ in self.screen(for: survey) },
                listWindows: { [] },
                watchHost: { _, _ in NoBrowsers() }
            )
        )
    }

    private func screen(for survey: CaptureSurvey) -> DesktopScreen {
        let (apps, windows) = lock.withLock { (self.apps, self.windows) }
        return DesktopScreen(
            plan: CaptureFilterPlan.make(
                apps: apps,
                windows: windows,
                exclusions: survey.exclusions,
                ownProcessID: survey.ownProcessID
            ),
            opened: { stream in self.lock.withLock { self.opened.append(stream) } }
        )
    }
}

private func leavingOut(_ bundleIDs: Set<String>) -> ExclusionList {
    ExclusionList(bundleIDs: bundleIDs, hosts: [], privateWindowMarkers: ["Private Window"])
}

private func recorder(
    of desktop: Desktop,
    frontWindow: FakeFrontWindow = FakeFrontWindow()
) throws -> FrameRecorder {
    var context = try VisualTestFolder().context
    context.config.exclusions = leavingOut(["test.secrets"])
    let encoding = EncoderGate()
    encoding.open()
    return FrameRecorder(
        context: context,
        source: desktop.source(),
        frontWindow: frontWindow,
        segmentDuration: 300,
        now: { moment(10) },
        makeEncoder: { HoldingEncoder(width: $0, height: $1, gate: encoding) },
        restartTiming: RestartTiming(first: 0.01, longest: 0.01)
    )
}

@Suite(.timeLimit(.minutes(1))) struct RestartPrivacyTests {
    @Test func picturesAfterAnInterruptionLeaveOutWhatOpenedMeanwhile() async throws {
        let desktop = Desktop()
        let frames = try recorder(of: desktop)
        try await frames.start()
        try await waitUntil(within: 10) { desktop.streams.count == 1 }
        let before = try #require(desktop.streams.first)
        #expect(before.plan.streamProcessIDs == [11])
        #expect(before.plan.exceptedWindowIDs.isEmpty)

        desktop.open(Desktop.secretWindow, of: Desktop.secrets)
        desktop.open(Desktop.privateWindow)
        before.interrupt()
        try await waitUntil(within: 10) { desktop.streams.count == 2 }
        #expect(desktop.streams.count == 2)
        let after = try #require(desktop.streams.last)
        #expect(after.plan.streamProcessIDs == [11])
        #expect(after.plan.leftOutProcessIDs == [12])
        #expect(after.plan.exceptedWindowIDs == [103])
        await frames.stop()
    }

    @Test func aNewStartUsesTheNewestListOfAppsToLeaveOut() async throws {
        let desktop = Desktop()
        desktop.open(Desktop.secretWindow, of: Desktop.secrets)
        let source = desktop.source()
        for (count, bundleIDs) in [Set<String>(), ["test.secrets"]].enumerated() {
            try await source.start(
                settings: FrameSourceSettings(
                    resolutionScale: 1,
                    maxFramesPerSecond: 1,
                    exclusions: leavingOut(bundleIDs)
                ),
                onFrame: { _ in },
                onStop: { _ in }
            )
            #expect(desktop.streams.count == count + 1)
            await source.stop()
        }
        #expect(desktop.streams.map(\.plan.streamProcessIDs) == [[11, 12], [11]])
    }

    @Test func noPictureIsKeptAfterAnInterruptionWhileAPrivateWindowIsInFront() async throws {
        let desktop = Desktop()
        let front = FakeFrontWindow()
        let frames = try recorder(of: desktop, frontWindow: front)
        try await frames.start()
        try await waitUntil(within: 10) { desktop.streams.count == 1 }
        let before = try #require(desktop.streams.first)
        before.send(squareFrame(x: 0, at: 1))
        try await waitUntil(within: 20) { await frames.frameCounts().kept == 1 }
        #expect(await frames.frameCounts().kept == 1)

        front.set(.privateWindow)
        before.interrupt()
        try await waitUntil(within: 10) { desktop.streams.count == 2 }
        #expect(desktop.streams.count == 2)
        let after = try #require(desktop.streams.last)
        try await waitUntil(within: 10) { await frames.statusLine().hasPrefix("recording") }
        after.send(squareFrame(x: 40, at: 2))
        try await waitUntil(within: 20) { await frames.frameCounts().droppedForPrivacy == 1 }
        #expect(await frames.frameCounts().droppedForPrivacy == 1)
        #expect(await frames.frameCounts().kept == 1)

        front.set(nil)
        after.send(squareFrame(x: 80, at: 3))
        try await waitUntil(within: 20) { await frames.frameCounts().kept == 2 }
        #expect(await frames.frameCounts().kept == 2)
        await frames.stop()
    }
}
