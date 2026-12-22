import CoreGraphics
import CoreVideo
import Foundation
import RecallCore
import ScreenCaptureKit
import Testing
import os

@testable import RecallScreen

private final class PlainEncoder: VideoSegmentEncoder, @unchecked Sendable {
    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool { true }

    func finish(at offset: TimeInterval) async throws -> Data { Data("movie".utf8) }

    func cancel() {}
}

private final class MadeStream: CapturedDisplay, @unchecked Sendable {
    let displayID: UInt32 = 1
    let request: StreamRequest
    private let lock = NSLock()
    private var contents: FilterContents
    private var coming: FilterContents?
    private var changes = 0
    private var stops = 0

    init(_ request: StreamRequest, showing plan: CaptureFilterPlan) {
        self.request = request
        contents = plan.contents
    }

    var shown: FilterContents { lock.withLock { contents } }
    var updates: Int { lock.withLock { changes } }
    var hasStopped: Bool { lock.withLock { stops > 0 } }

    func prepares(_ plan: CaptureFilterPlan) { lock.withLock { coming = plan.contents } }
    func start() async throws {}
    func retire() {}
    func stop() async { lock.withLock { stops += 1 } }
    func rest(_ resting: Bool) async {}
    func update(_ filter: SCContentFilter) async -> Bool {
        lock.withLock {
            changes += 1
            guard let coming else { return false }
            contents = coming
            self.coming = nil
            return true
        }
    }
    func takeTicketDenial() -> Bool { false }
    func steadyCounts() -> SteadyCounts? { nil }

    func sends(_ number: Int) {
        request.onFrame(squareFrame(x: number % 8 * 20, at: TimeInterval(number) * 10))
    }
}

private final class Studio: @unchecked Sendable {
    let world = WindowWorld()
    let canNameWindows: Bool
    private let lock = NSLock()
    private var made: [MadeStream] = []

    init(canNameWindows: Bool = true) {
        self.canNameWindows = canNameWindows
        world.opens(1, of: 10, title: "Notes")
        world.opens(2, of: 20, title: "Docs")
    }

    var streams: [MadeStream] { lock.withLock { made } }

    lazy var source = ScreenCaptureFrameSource(
        deadline: CaptureDeadline(),
        system: CaptureSystem(
            isAllowed: { true },
            canNameWindows: canNameWindows,
            look: { [weak self] survey in
                guard let self else { throw CancellationError() }
                let plan = self.plan(for: survey)
                let display = StartingDisplay(displayID: 1, frame: Self.screen) { request in
                    let stream = MadeStream(request, showing: plan)
                    self.lock.withLock { self.made.append(stream) }
                    return stream
                }
                return StartingScreen(plan: plan, displays: [display])
            },
            listWindows: { [world] in world.onScreen },
            followsChanges: false
        )
    )

    static let screen = CGRect(x: 0, y: 0, width: 1_000, height: 700)

    func plan(for survey: CaptureSurvey) -> CaptureFilterPlan {
        let seen = world.survey()
        return CaptureFilterPlan.make(
            apps: seen.apps,
            windows: seen.windows,
            exclusions: WindowWorld.exclusions,
            ownProcessID: WindowWorld.ownProcessID,
            browserReads: seen.reads,
            recordingEvidence: survey.recordingEvidence,
            checkedBrowserWindows: survey.checkedBrowserWindows
        )
    }

    func checks(later: Duration = .zero) async throws {
        let flow = try #require(await source.flow)
        let plan = plan(for: await source.captureSurvey())
        let stream = streams.last
        let found = FoundScreen(
            plan: plan,
            startedAt: .now + later,
            listed: world.survey().owners,
            makeFilter: { _ in
                stream?.prepares(plan)
                return SCContentFilter()
            }
        )
        await source.use(found, for: flow)
    }

    func isOpen() async -> Bool {
        await source.flow?.fillTicket(onDisplay: 1, at: Self.screen) != nil
    }

    func start(_ trial: VisualTrial) async throws {
        try await source.start(
            settings: FrameSourceSettings(
                resolutionScale: 1,
                maxFramesPerSecond: 1,
                exclusions: WindowWorld.exclusions,
                trial: trial
            ),
            onFrame: { _ in },
            onStop: { _ in }
        )
    }
}

private let on = VisualTrial(checkedBrowserWindows: true)

@Test(arguments: [
    (VisualTrial.off, true, false), (on, false, false), (on, true, true),
    (VisualTrial(steadySampling: true, checkedBrowserWindows: true), true, false),
    (VisualTrial(keepUnreadAddressLocally: true, checkedBrowserWindows: true), true, false),
])
func streamsLeaveAttachedWindowsOutOnlyWhenBrowsersAreNamedByWindow(
    trial: VisualTrial,
    canNameWindows: Bool,
    names: Bool
) async throws {
    let studio = Studio(canNameWindows: canNameWindows)
    try await studio.start(trial)
    let stream = try #require(studio.streams.first)
    #expect(studio.streams.count == 1)
    #expect(stream.request.childWindows == !names)
    #expect(stream.shown.isWindowByWindow == names)
    #expect(stream.shown.apps == (names ? [10, 11] : [10, 11, 20, 21]))
    #expect(await studio.source.captureSurvey().checkedBrowserWindows == names)
    #expect(await studio.isOpen())
    await studio.source.stop()
}

@Test func aHiddenWindowMakesEvenTheFirstStreamStartTheOldWay() async throws {
    let studio = Studio()
    studio.world.opens(3, of: 10, title: "Private Browsing")
    try await studio.start(on)
    let stream = try #require(studio.streams.first)
    #expect(stream.request.childWindows)
    #expect(stream.shown.exceptions == [3])
    await studio.source.stop()
}

@Test func aFilterThatDoesNotFitIsNeverSentToTheStream() async throws {
    let studio = Studio()
    try await studio.start(on)
    let stream = try #require(studio.streams.first)
    studio.world.opens(3, of: 20)
    try await studio.checks()
    #expect(stream.updates == 1)
    #expect(stream.shown.exceptions == [2, 3])
    #expect(await studio.isOpen())
    studio.world.opens(4, of: 10, title: "Private Browsing")
    #expect(await !studio.isOpen())
    try await studio.checks()
    #expect(stream.updates == 1)
    #expect(stream.shown.exceptions == [2, 3] && stream.shown.isWindowByWindow)
    #expect(await !studio.isOpen())
    await studio.source.stop()
}

@Test(.timeLimit(.minutes(1)))
func changingTheWayClosesTheGateAndStartsNewStreams() async throws {
    let studio = Studio()
    let test = try VisualTestFolder()
    let recorder = FrameRecorder(
        context: test.context,
        source: studio.source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(1_000) },
        makeEncoder: { PlainEncoder(width: $0, height: $1) },
        restartTiming: RestartTiming(first: 0, wait: { _ in })
    )
    var state = RecordingState()
    state.visualTrial = on
    await recorder.apply(state)
    try await recorder.start()
    let first = try #require(studio.streams.first)
    #expect(!first.request.childWindows)
    first.sends(1)
    try await studio.checks()
    try await waitUntil(within: 20) { await recorder.frameCounts().kept == 1 }
    #expect(await recorder.frameCounts().kept == 1)

    studio.world.opens(3, of: 10, title: "Private Browsing")
    for _ in 1...3 {
        #expect(await !studio.isOpen())
        #expect(studio.streams.count == 1)
        first.sends(2)
        try await studio.checks()
    }
    try await waitUntil(within: 20) {
        guard studio.streams.count == 2 else { return false }
        return await studio.isOpen()
    }
    let second = try #require(studio.streams.last)
    #expect(studio.streams.count == 2)
    #expect(first.updates == 0 && first.hasStopped)
    #expect(second.request.childWindows)
    #expect(second.shown.exceptions == [3] && !second.shown.isWindowByWindow)
    first.sends(3)
    second.sends(4)
    try await studio.checks()
    try await waitUntil(within: 20) { await recorder.frameCounts().kept == 2 }
    #expect(await recorder.frameCounts().seen == 2)

    studio.world[3] = nil
    try await studio.checks()
    try await studio.checks(later: .seconds(110))
    #expect(studio.streams.count == 2)
    try await studio.checks(later: .seconds(130))
    try await waitUntil(within: 20) {
        guard studio.streams.count == 3 else { return false }
        return await studio.isOpen()
    }
    let third = try #require(studio.streams.last)
    #expect(second.hasStopped)
    #expect(!third.request.childWindows)
    #expect(third.shown.isWindowByWindow)
    await recorder.stop()
    #expect(third.hasStopped)
}
