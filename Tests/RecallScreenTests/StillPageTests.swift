import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit
import Testing
import os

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

private final class Away: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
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

    init(displays count: UInt32 = 1, away: @escaping @Sendable () -> Bool = { false }) async throws
    {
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
        await source.beginFlow(
            flow,
            plan: desk.checked,
            displays: displays.map(\.displayID),
            arrival: ArrivalBlock(isBlocked: away)
        )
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
    #expect(rig.flow.ledger.snapshot.lines.first?.contains("0 released, 1 asked for") == true)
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

@Test func aNormalPictureThatComesFirstIsEnough() async throws {
    let rig = try await Rig()
    rig.desk.open("Board")
    rig.frame()
    await rig.survey()
    rig.desk.pass(.milliseconds(500))
    rig.frame()
    await rig.ticks()
    #expect(rig.requests == [0])
    #expect(await rig.survey().count == 1)
    await rig.ticks(10)
    #expect(rig.requests == [0])
}

@Test func aPictureFromBeforeThePageOpenedIsNotEnough() async throws {
    let rig = try await Rig()
    rig.frame()
    rig.desk.pass(.milliseconds(500))
    rig.desk.open("Board")
    rig.frame()
    #expect(await rig.survey().count == 1)
    await rig.ticks()
    #expect(rig.requests == [1])
}

@Test func pagesOpenedQuicklyAfterEachOtherGetOnePictureForTheLast() async throws {
    let rig = try await Rig()
    for title in ["Board", "Garden", "Kitchen", "Attic"] {
        rig.desk.open(title)
        rig.frame()
        rig.desk.pass(.milliseconds(700))
        await rig.survey()
        await rig.source.periodicRefresh(for: rig.flow, resting: false)
    }
    #expect(rig.requests == [0])
    await rig.ticks()
    #expect(rig.requests == [1])
}

@Test func aPictureOfAPageThatChangedMeanwhileIsDropped() async throws {
    let rig = try await Rig()
    rig.desk.open("Board")
    rig.frame()
    await rig.survey()
    await rig.ticks()
    let ticket = try #require(rig.flow.fillTicket(onDisplay: 1, at: places[1] ?? .zero))
    rig.desk.open("Private Browsing")
    rig.frame(ticket: ticket)
    #expect(rig.flow.held.count == 0)
    #expect(await rig.survey().isEmpty)
}

@Test func aPageThatNeverPassesTheCheckIsNeverAskedFor() async throws {
    let rig = try await Rig()
    rig.desk.open("Private Browsing")
    rig.frame()
    await rig.ticks(20)
    #expect(rig.requests == [0])
}

@Test func aRequestThatBringsNothingIsRepeatedTwiceAtMost() async throws {
    let rig = try await Rig()
    rig.desk.open("Board")
    rig.frame()
    await rig.survey()
    var after: [Int] = []
    for _ in 0..<12 {
        await rig.ticks()
        after += rig.requests
    }
    #expect(after == [1, 1, 1, 2, 2, 2, 3, 3, 3, 3, 3, 3])
}

@Test func aPageWhoseTitleKeepsChangingIsAskedForAtMostEveryFiveSeconds() async throws {
    let rig = try await Rig()
    for second in 0..<30 {
        rig.desk.open("Timer \(second)")
        rig.frame()
        await rig.survey()
        await rig.ticks()
    }
    #expect((8...12).contains(rig.requests[0]))
}

@Test func nothingIsAskedForWhileThePersonIsAway() async throws {
    let away = Away()
    let rig = try await Rig(away: { away.isOn })
    rig.desk.open("Board")
    rig.frame()
    await rig.survey()
    away.isOn = true
    await rig.ticks(5)
    #expect(rig.requests == [0])
    away.isOn = false
    await rig.ticks()
    #expect(rig.requests == [1])
}

@Test func nothingIsAskedForOnceRecordingStops() async throws {
    let rig = try await Rig()
    rig.desk.open("Board")
    rig.frame()
    await rig.survey()
    await rig.source.stop()
    await rig.ticks(5)
    #expect(rig.requests == [0])
    #expect(!rig.flow.takeMissedPicture(on: 1))
}

@Test func onlyTheDisplayThatMissedAPictureIsAsked() async throws {
    let rig = try await Rig(displays: 2)
    rig.desk.open("Notes", in: 201)
    await rig.survey()
    rig.desk.open("Board")
    rig.frame(on: 1)
    await rig.survey()
    rig.frame(on: 2)
    await rig.ticks()
    #expect(rig.requests == [1, 0])
}

@Test func aNewWindowIsCheckedBeforeAPictureIsAskedFor() async throws {
    let rig = try await Rig()
    rig.frame()
    rig.flow.windowAppeared(at: rig.desk.time)
    await rig.ticks(3)
    #expect(rig.requests == [0])
    await rig.survey()
    await rig.ticks()
    #expect(rig.requests == [1])
}

@Test func aPageGetsItsPictureAfterAPopUpClosedWithoutAFilterChange() async throws {
    let rig = try await Rig()
    let updates = OSAllocatedUnfairLock(initialState: 0)
    func survey(
        _ plan: CaptureFilterPlan,
        listed: [UInt32: Int32]
    ) async -> FrameFlow.Surveyed {
        await rig.flow.surveyed(
            startedAt: rig.desk.time,
            plan: plan,
            displays: [1],
            listed: listed
        ) { _ in
            updates.withLock { $0 += 1 }
            return true
        }
    }
    rig.desk.open("Board")
    rig.frame()
    var hiding = rig.desk.checked
    hiding.exceptedWindowIDs = [900]
    _ = await survey(hiding, listed: [200: 12, 900: 12])
    rig.desk.pass(.milliseconds(500))
    let closed = await survey(rig.desk.checked, listed: [200: 12])
    #expect(!closed.filterChanged)
    rig.desk.pass(.seconds(1))
    await rig.source.periodicRefresh(for: rig.flow, resting: false)
    #expect(rig.requests == [0])
    await rig.ticks()
    #expect(rig.requests == [1])
    let ticket = try #require(rig.flow.fillTicket(onDisplay: 1, at: places[1] ?? .zero))
    rig.frame(ticket: ticket)
    #expect(await survey(rig.desk.checked, listed: [200: 12]).released.count == 1)
    #expect(updates.withLock { $0 } == 1)
}

@Test func aLateDropKeepsTheTriesAlreadyUsed() {
    let missed = MissedPictures()
    let frame = squareFrame(x: 0, at: 0)
    var time = frame.heldAt
    missed.changed(on: 1, at: time)
    for _ in 0..<MissedPictures.mostTries {
        time += .seconds(6)
        #expect(missed.isDue(on: 1, at: time))
        missed.asked(on: 1, at: time)
        missed.released([frame])
        #expect(!missed.isDue(on: 1, at: time + .seconds(6)))
        missed.droppedLate(frame)
    }
    #expect(!missed.isDue(on: 1, at: time + .seconds(6)))
}

@Test func aLateDropNeverReplacesANewerChange() {
    let missed = MissedPictures()
    let frame = squareFrame(x: 0, at: 0)
    missed.changed(on: 1, at: frame.heldAt)
    missed.released([frame])
    missed.changed(on: 1, at: frame.heldAt + .seconds(3))
    missed.droppedLate(frame)
    #expect(!missed.isDue(on: 1, at: frame.heldAt + .milliseconds(3_500)))
    #expect(missed.isDue(on: 1, at: frame.heldAt + .seconds(4)))
}
