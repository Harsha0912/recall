import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit
import Testing

@testable import RecallScreen

private final class Desk: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock.now
    private var listed: [UInt32: OnScreenWindow] = [:]

    var time: ContinuousClock.Instant { lock.withLock { instant } }
    var windows: [OnScreenWindow] {
        lock.withLock { listed.values.sorted { $0.windowID < $1.windowID } }
    }

    func pass(_ duration: Duration) { lock.withLock { instant += duration } }

    func open(_ title: String, in window: UInt32 = 200) {
        let place = CGRect(x: window == 200 ? 100 : 1_100, y: 100, width: 400, height: 300)
        lock.withLock {
            listed[window] = OnScreenWindow(
                windowID: window,
                processID: 12,
                title: title,
                frame: place
            )
        }
    }

    var checked: CaptureFilterPlan {
        var plan = CaptureFilterPlan(includedProcessIDs: [12], exceptedWindowIDs: [])
        plan.browserProcessIDs = [12]
        plan.clearedBrowserWindows = lock.withLock { listed.mapValues(\.title) }
        return plan
    }
}

private final class StillDisplay: CapturedDisplay, @unchecked Sendable {
    let displayID: UInt32
    private let lock = NSLock()
    private var asked = 0
    init(_ id: UInt32) { displayID = id }
    var requests: Int { lock.withLock { asked } }
    func start() async throws {}
    func retire() {}
    func stop() async {}
    func rest(_ resting: Bool) async {}
    func update(_ filter: SCContentFilter) async -> Bool { true }
    func takeTicketDenial() -> Bool { false }
    func steadyCounts() -> SteadyCounts? { nil }
    func picture(ownWindow: Bool) { lock.withLock { asked += 1 } }
}

private let places: [UInt32: CGRect] = [
    1: CGRect(x: 0, y: 0, width: 1_000, height: 800),
    2: CGRect(x: 1_000, y: 0, width: 1_000, height: 800),
]

private struct Rig {
    let desk = Desk()
    let source = ScreenCaptureFrameSource()
    let flow: FrameFlow
    let displays: [StillDisplay]

    init(displays count: UInt32 = 1) async throws {
        desk.open("Start")
        flow = FrameFlow(
            maxFramesPerSecond: 1,
            displays: Int(count),
            exclusions: .defaults,
            ledger: FrameLedger(),
            listWindows: { [desk] in desk.windows },
            now: { [desk] in desk.time }
        )
        displays = (1...count).map(StillDisplay.init)
        await source.beginFlow(flow, plan: desk.checked, displays: displays.map(\.displayID))
        for display in displays { try await source.startDisplay(display) }
    }

    @discardableResult
    func frame(on display: UInt32 = 1, ticket: FillTicket? = nil) -> Bool {
        var frame = squareFrame(x: 10, at: 0, displayID: display)
        frame.heldAt = desk.time
        frame.fillTicket = ticket
        if ticket != nil { frame.origin = .snapshot }
        return flow.arrived(frame, onDisplayAt: places[display] ?? .zero)
    }

    @discardableResult
    func survey(tightened: Bool = false) async -> [ScreenFrame] {
        var plan = desk.checked
        if tightened { plan.exceptedWindowIDs = [900] }
        let displays = displays.map(\.displayID)
        return await flow.surveyed(startedAt: desk.time, plan: plan, displays: displays) { _ in
            true
        }
        .released
    }

    func ticks(_ count: Int = 1) async {
        for _ in 0..<count {
            desk.pass(.seconds(2))
            await source.periodicRefresh(for: flow, resting: false)
        }
    }

    var requests: [Int] { displays.map(\.requests) }
}

@Test func aStillPageGetsOnePictureOnceItsTitleIsChecked() async throws {
    let rig = try await Rig()
    rig.desk.open("Board")
    #expect(rig.frame())
    await rig.ticks(2)
    #expect(rig.requests == [0])
    await rig.survey()
    await rig.ticks()
    #expect(rig.requests == [1])
    let ticket = try #require(rig.flow.fillTicket(onDisplay: 1, at: places[1] ?? .zero))
    rig.frame(ticket: ticket)
    #expect(await rig.survey().count == 1)
    await rig.ticks(10)
    #expect(rig.requests == [1])
}

@Test func aPageHeldBackWhileTheFilterSettlesGetsItsPictureAfterwards() async throws {
    let rig = try await Rig()
    await rig.survey(tightened: true)
    rig.desk.pass(.milliseconds(500))
    rig.frame()
    rig.desk.pass(.milliseconds(1_200))
    await rig.source.periodicRefresh(for: rig.flow, resting: false)
    #expect(rig.requests == [0])
    await rig.ticks()
    #expect(rig.requests == [1])
}
