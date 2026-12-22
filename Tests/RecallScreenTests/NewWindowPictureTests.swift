import CoreGraphics
import CoreVideo
import Foundation
import RecallCore
import ScreenCaptureKit
import Testing
import os

@testable import RecallScreen

private let places: [UInt32: CGRect] = [
    1: CGRect(x: 0, y: 0, width: 1_000, height: 800),
    2: CGRect(x: 1_000, y: 0, width: 1_000, height: 800),
]

private final class Desk: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock.now
    private var listed: [UInt32: OnScreenWindow] = [:]
    private var refused: Set<UInt32> = []
    private var away = false
    private var started: Set<Int32> = []
    let namesWindows: Bool

    init(namesWindows: Bool) { self.namesWindows = namesWindows }

    var time: ContinuousClock.Instant { lock.withLock { instant } }
    var windows: [OnScreenWindow] {
        lock.withLock { listed.values.sorted { $0.windowID > $1.windowID } }
    }
    var isAway: Bool {
        get { lock.withLock { away } }
        set { lock.withLock { away = newValue } }
    }

    func pass(_ duration: Duration) { lock.withLock { instant += duration } }

    func open(
        _ window: UInt32,
        _ title: String,
        on display: UInt32 = 1,
        at frame: CGRect? = nil,
        allowed: Bool = true
    ) {
        let place = frame ?? (places[display] ?? .zero).insetBy(dx: 200, dy: 200)
        lock.withLock {
            listed[window] = OnScreenWindow(
                windowID: window,
                processID: 12,
                title: title,
                frame: place
            )
            if allowed { refused.remove(window) } else { refused.insert(window) }
        }
    }

    func start(app: Int32) { lock.withLock { _ = started.insert(app) } }

    func close(_ window: UInt32) { lock.withLock { listed[window] = nil } }

    var found: FoundScreen {
        lock.withLock {
            var plan = CaptureFilterPlan(includedProcessIDs: [10, 12], exceptedWindowIDs: [])
            plan.browserProcessIDs = [12]
            plan.bundleIDs = [12: "com.google.Chrome"]
            let allowed = listed.filter { !refused.contains($0.key) && !$0.value.title.isEmpty }
            plan.clearedBrowserWindows = allowed.mapValues(\.title)
            plan.includedProcessIDs.formUnion(started)
            if namesWindows {
                plan.windowByWindow = [12]
                plan.shownWindows = allowed.mapValues(\.processID)
            } else {
                plan.exceptedWindowIDs = Set(listed.keys).subtracting(allowed.keys)
            }
            return FoundScreen(
                plan: plan,
                startedAt: instant,
                listed: listed.mapValues(\.processID),
                makeFilter: { _ in SCContentFilter() }
            )
        }
    }
}

private final class SlowDisplay: CapturedDisplay, @unchecked Sendable {
    enum Event: Equatable { case picture, change }

    let displayID: UInt32
    private let lock = NSLock()
    private var seen: [Event] = []
    private var tickets: [FillTicket] = []
    private var waiting: CheckedContinuation<Bool, Never>?
    private var retired = false
    private var missed = 0
    private var stuck = false
    private var place: CGRect
    private var requests: RequestedPictureRule

    init(_ id: UInt32) {
        displayID = id
        place = places[id] ?? .zero
        requests = RequestedPictureRule(steady: false, childWindows: false, place: place)
    }

    var events: [Event] { lock.withLock { seen } }
    var asked: [FillTicket] { lock.withLock { tickets } }
    var changes: Int { lock.withLock { seen.count { $0 == .change } } }
    var isChanging: Bool { lock.withLock { waiting != nil } }
    var isRetired: Bool { lock.withLock { retired } }
    var otherRequests: Int { lock.withLock { missed } }

    func start() async throws {}
    func retire() { lock.withLock { retired = true } }
    func stop() async {}
    func rest(_ resting: Bool) async {}
    func takeTicketDenial() -> Bool { false }
    func steadyCounts() -> SteadyCounts? { nil }
    func picture(ownWindow: Bool) { lock.withLock { missed += 1 } }

    func picture(
        showing filter: SCContentFilter,
        requestedAt: Date,
        ticket: FillTicket
    ) -> Bool {
        lock.withLock {
            if !stuck { _ = requests.mayDeliver(at: place) }
            guard requests.begins(isDelivering: !retired, at: place) else { return false }
            seen.append(.picture)
            tickets.append(ticket)
            return true
        }
    }

    func neverAnswers() { lock.withLock { stuck = true } }

    func moves(to place: CGRect) { lock.withLock { self.place = place } }

    func mayDeliver() -> Bool { lock.withLock { requests.mayDeliver(at: place) } }

    func update(_ filter: SCContentFilter) async -> Bool {
        await withCheckedContinuation { continuation in
            lock.withLock {
                seen.append(.change)
                waiting = continuation
            }
        }
    }

    func finish(_ succeeded: Bool = true) {
        let continuation = lock.withLock {
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(returning: succeeded)
    }
}

extension ScreenCaptureFrameSource {
    fileprivate func begins(with plan: CaptureFilterPlan, at time: ContinuousClock.Instant) {
        way.wants(plan.isWindowByWindow)
        way.started(with: plan, at: time)
    }
}

private struct Rig {
    let desk: Desk
    let source: ScreenCaptureFrameSource
    let flow: FrameFlow
    let displays: [SlowDisplay]
    let looks = OSAllocatedUnfairLock(initialState: 0)

    init(displays count: UInt32 = 1, namesWindows: Bool = true) async throws {
        let desk = Desk(namesWindows: namesWindows)
        self.desk = desk
        source = ScreenCaptureFrameSource(
            deadline: CaptureDeadline(sleep: { _ in try await Task.sleep(for: .seconds(600)) })
        )
        desk.open(200, "Docs")
        flow = FrameFlow(
            maxFramesPerSecond: 1,
            displays: Int(count),
            exclusions: .defaults,
            ledger: FrameLedger(write: { _ in }),
            listWindows: { desk.windows },
            now: { desk.time }
        )
        displays = (1...count).map(SlowDisplay.init)
        await source.begins(with: desk.found.plan, at: desk.time)
        await source.beginFlow(
            flow,
            plan: desk.found.plan,
            displays: displays.map(\.displayID),
            arrival: ArrivalBlock(isBlocked: { desk.isAway })
        )
        for display in displays { try await source.startDisplay(display) }
        for display in displays { frame(on: display.displayID) }
        _ = await flow.surveyed(
            startedAt: desk.time,
            plan: desk.found.plan,
            displays: displays.map(\.displayID)
        ) { _ in true }
        desk.pass(.seconds(3))
    }

    var display: SlowDisplay { displays[0] }

    @discardableResult
    func frame(
        on display: UInt32 = 1,
        ticket: FillTicket? = nil,
        pixels: CVPixelBuffer? = nil
    ) -> ScreenFrame {
        var frame = squareFrame(x: 10, at: 0, displayID: display)
        frame.pixelBuffer = pixels ?? frame.pixelBuffer
        frame.heldAt = desk.time
        frame.fillTicket = ticket
        if ticket != nil { frame.origin = .snapshot }
        if !desk.isAway { _ = flow.arrived(frame, onDisplayAt: places[display] ?? .zero) }
        return frame
    }

    func answer(_ ticket: FillTicket, after delay: Duration = .milliseconds(35)) {
        desk.pass(delay)
        guard displays.first(where: { $0.displayID == ticket.displayID })?.mayDeliver() == true
        else { return }
        frame(on: ticket.displayID, ticket: ticket)
    }

    func check() -> Task<Void, Never> {
        let found = desk.found
        return Task { [source, flow, desk, looks] in
            await source.use(found, for: flow) { _ in
                looks.withLock { $0 += 1 }
                return desk.found
            }
        }
    }

    func changing(_ index: Int = 0) async throws -> Task<Void, Never> {
        let checking = check()
        try await waitUntil(within: 20) { displays[index].isChanging }
        #expect(displays[index].isChanging)
        return checking
    }

    func step(after delay: Duration = .milliseconds(500)) async {
        desk.pass(delay)
        await source.newWindows?.step()
    }

    func windowsChanged(after delay: Duration = .milliseconds(500)) async {
        desk.pass(delay)
        await source.newWindows?.windowsChanged()
    }

    func finish(_ checking: Task<Void, Never>, _ succeeded: Bool = true) async {
        desk.pass(.seconds(4))
        let finishing = Task { [displays] in
            while !Task.isCancelled {
                for display in displays { display.finish(succeeded) }
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        await checking.value
        finishing.cancel()
    }

    func survey(
        _ apply: @escaping @Sendable (UInt32) -> Bool
    ) async -> FrameFlow.Surveyed {
        desk.pass(.milliseconds(100))
        let found = desk.found
        return await flow.surveyed(
            startedAt: desk.time,
            plan: found.plan,
            displays: displays.map(\.displayID),
            listed: found.listed
        ) { apply($0) }
    }

    func release() async -> [ScreenFrame] { await survey { _ in true }.released }

    var held: Int { flow.held.count }

    var heldRequests: Int { flow.held.count { $0.fillTicket?.wanted != nil } }

    func holdPictureOfSecondWindow() async throws -> Task<Void, Never> {
        desk.open(201, "Maps")
        let checking = try await changing()
        desk.open(202, "Mail")
        await windowsChanged()
        let ticket = try #require(display.asked.last)
        #expect(ticket.windows.contains { $0.windowID == 202 })
        answer(ticket)
        #expect(heldRequests == 1)
        return checking
    }
}

private func blackPixels() -> CVPixelBuffer? {
    PixelBuffers.make(width: 320, height: 192) {
        $0.setFillColor(gray: 0, alpha: 1)
        $0.fill(CGRect(x: 0, y: 0, width: 320, height: 192))
    }
}

@Suite(.timeLimit(.minutes(1))) struct NewWindowPictureTests {
    @Test func aNewWindowGetsItsPictureBeforeTheSlowChangeEnds() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        #expect(rig.display.events == [.picture, .change])
        let ticket = try #require(rig.display.asked.first)
        #expect(ticket.windows.contains { $0.windowID == 201 })
        #expect(ticket.wanted?.plan == rig.desk.found.plan)
        let plan = rig.desk.found.plan
        #expect(ticket.filter == FilterInEffect(plan, streams: [plan.contents]))
        #expect(!ticket.filter.mayLack(windowID: 201, processID: 12))
        let before = rig.held
        rig.answer(ticket)
        #expect(rig.held == before + 1)
        #expect(rig.display.isChanging)
        await rig.finish(checking)
        let released = await rig.release()
        #expect(released.contains { $0.fillTicket == ticket })
        #expect(rig.display.changes == 1)
    }

    @Test(arguments: ["Bank", ""]) func aWindowThatIsNotAllowedIsNeverAskedFor(
        _ title: String
    ) async throws {
        let rig = try await Rig()
        rig.desk.open(201, title, allowed: false)
        await rig.check().value
        #expect(rig.display.events == [])
        #expect(rig.flow.wanted.current == nil)
    }

    @Test func aWindowThatTurnsPrivateMeanwhileMeansNoPicture() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        let ticket = try #require(rig.display.asked.first)
        let before = rig.held
        rig.desk.open(201, "Maps (Incognito)", allowed: false)
        rig.answer(ticket)
        #expect(rig.held == before)
        await rig.finish(checking)
        #expect(await rig.release().allSatisfy { $0.fillTicket == nil })
    }

    @Test func aWindowThatTurnsExcludedUnderTheSameTitleMeansNoPicture() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        let first = try #require(rig.display.asked.first)
        rig.answer(first)
        rig.frame()
        #expect(rig.held > 0)
        await rig.step()
        await rig.step(after: .seconds(2))
        let second = try #require(rig.display.asked.last)
        #expect(second != first)
        rig.desk.open(201, "Maps", allowed: false)
        let requested = rig.heldRequests
        #expect(requested == 1)
        let before = rig.held
        await rig.windowsChanged(after: .zero)
        #expect(rig.flow.gate.isClosed)
        #expect(rig.heldRequests == 0)
        #expect(rig.held == before - requested)
        rig.answer(second)
        rig.frame()
        #expect(rig.held == before - requested)
        let asked = rig.display.asked.count
        await rig.step(after: .seconds(3))
        #expect(rig.display.asked.count == asked)
        await rig.finish(checking)
    }

    @Test func aPictureFromAnOlderCheckIsDropped() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        await rig.step()
        let old = try #require(rig.display.asked.last)
        rig.desk.open(202, "Mail")
        await rig.windowsChanged(after: .milliseconds(20))
        #expect(rig.display.asked.last?.wanted != old.wanted)
        let before = rig.held
        rig.answer(old, after: .zero)
        #expect(rig.held == before)
        await rig.finish(checking)
    }

    @Test func aPictureThatTakesTooLongIsDroppedAndAskedForAgain() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        let before = rig.held
        rig.answer(try #require(rig.display.asked.first), after: .milliseconds(200))
        #expect(rig.held == before)
        await rig.step(after: .milliseconds(300))
        #expect(rig.display.asked.count == 2)
        rig.answer(try #require(rig.display.asked.last))
        #expect(rig.held == before + 1)
        await rig.finish(checking)
    }

    @Test(arguments: [4, 12]) func thePictureIsRepeatedEveryTwoSecondsUntilTheChangeEnds(
        _ seconds: Int
    ) async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        let before = rig.held
        var answered = 0
        for _ in 0..<(seconds * 2) {
            if rig.display.asked.count > answered {
                rig.answer(try #require(rig.display.asked.last), after: .zero)
                answered += 1
            }
            await rig.step()
        }
        #expect(rig.display.asked.count == seconds / 2 + 1)
        #expect(rig.held == before + answered)
        #expect(rig.looks.withLock { $0 } == 0)
        await rig.finish(checking)
        #expect(rig.display.changes == 1)
        #expect(await rig.release().contains { $0.fillTicket != nil })
    }

    @Test(arguments: [4, 12]) func picturesThatAlwaysComeTooLateAreAskedForLessAndNeverUsed(
        _ seconds: Int
    ) async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        let before = rig.held
        var answered = 0
        for _ in 0..<(seconds * 2) {
            await rig.step()
            if rig.display.asked.count > answered {
                rig.answer(rig.display.asked[answered], after: .milliseconds(200))
                answered += 1
            }
        }
        #expect(rig.held == before)
        #expect((3...7).contains(rig.display.asked.count))
        await rig.finish(checking)
        rig.answer(try #require(rig.display.asked.last), after: .zero)
        #expect(rig.held == before)
        #expect(rig.display.changes == 1)
        #expect(await rig.release().allSatisfy { $0.fillTicket == nil })
    }

    @Test func aRequestThatIsNeverAnsweredIsTheOnlyOne() async throws {
        let rig = try await Rig()
        rig.display.neverAnswers()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        for _ in 0..<24 { await rig.step() }
        #expect(rig.display.asked.count == 1)
        #expect(rig.flow.ledger.snapshot.askedFor == 1)
        await rig.finish(checking)
        #expect(rig.display.changes == 1)
        let late = try #require(rig.display.asked.first)
        rig.answer(late)
        #expect(await rig.release().allSatisfy { $0.fillTicket == nil })
    }

    @Test(arguments: [1, 5, 11]) func aSecondWindowIsFoundHoweverLateItOpensInALongChange(
        _ seconds: Int
    ) async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        for turn in 0..<(seconds * 2) {
            rig.desk.open(201, "Maps \(turn)")
            await rig.step()
        }
        rig.desk.open(202, "Mail")
        await rig.windowsChanged(after: .zero)
        for _ in 0..<4 { await rig.step() }
        let ticket = try #require(rig.display.asked.last)
        #expect(ticket.wanted?.plan.shownWindowIDs == [200, 201, 202])
        #expect(rig.looks.withLock { $0 } <= 4 + seconds / 2 + 2)
        #expect(rig.display.changes == 1)
        await rig.finish(checking)
    }

    @Test func stoppingMeanwhileMeansNoPicture() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        let early = try #require(await rig.source.newWindows)
        let ticket = try #require(rig.display.asked.first)
        await rig.source.stop()
        #expect(rig.display.isRetired)
        rig.answer(ticket)
        #expect(rig.held == 0)
        rig.desk.pass(.seconds(3))
        await early.windowsChanged()
        #expect(rig.display.asked.count == 1)
        #expect(rig.looks.withLock { $0 } == 0)
        await rig.finish(checking)
        #expect(rig.flow.wanted.current == nil)
        #expect(rig.held == 0)
    }

    @Test func nothingIsAskedForWhileThePersonIsAway() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        rig.desk.isAway = true
        let checking = try await rig.changing()
        #expect(rig.display.events == [.change])
        await rig.step(after: .seconds(3))
        #expect(rig.display.asked.isEmpty)
        rig.desk.isAway = false
        await rig.step()
        #expect(rig.display.asked.count == 1)
        await rig.finish(checking)
    }

    @Test func aPictureAskedForBeforeADeleteIsNotSaved() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        let ticket = try #require(rig.display.asked.first)
        await rig.finish(checking)

        let source = FakeFrameSource()
        let recorder = FrameRecorder(
            context: try VisualTestFolder().context,
            source: source,
            frontWindow: FakeFrontWindow()
        )
        try await recorder.start()
        await recorder.discardBuffered()
        for (index, requestedAt) in [.now - .seconds(60), ContinuousClock.now].enumerated() {
            var late = squareFrame(x: 10, at: Double(index) * 5)
            late.origin = .snapshot
            late.fillTicket = FillTicket(
                issuer: ticket.issuer,
                change: ticket.change,
                displayID: ticket.displayID,
                filter: ticket.filter,
                windows: ticket.windows,
                front: ticket.front,
                visibility: ticket.visibility,
                requestedAt: requestedAt,
                wanted: ticket.wanted
            )
            late.heldAt = .now
            await source.send(late)
            try await waitUntil(within: 20) { await recorder.frameCounts().seen == index + 1 }
        }
        try await waitUntil(within: 20) { await recorder.frameCounts().kept == 1 }
        #expect(await recorder.frameCounts().seen == 2)
        #expect(await recorder.frameCounts().kept == 1)
        await recorder.stop()
    }

    @Test func aDisplayThatMovesMeanwhileMeansNoPicture() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        let ticket = try #require(rig.display.asked.first)
        let before = rig.held
        rig.display.moves(to: places[2] ?? .zero)
        rig.answer(ticket)
        #expect(rig.held == before)
        await rig.step(after: .seconds(3))
        #expect(rig.display.asked.count == 1)
        await rig.finish(checking)
    }

    @Test func theNoticeOfADisplayChangeEndsTheRequests() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        let ticket = try #require(rig.display.asked.first)
        let before = rig.held
        let reasons = OSAllocatedUnfairLock(initialState: [String]())
        ScreenCaptureFrameSource.displaysMoved(rig.flow) { reason in
            reasons.withLock { $0.append(reason) }
        }
        #expect(reasons.withLock { $0 } == [ScreenCaptureFrameSource.displaysChanged])
        rig.answer(ticket)
        #expect(rig.held == before)
        await rig.step(after: .seconds(3))
        #expect(rig.display.asked.count == 1)
        await rig.finish(checking)
    }

    @Test func theGateStaysClosedWhileTheNextChangeFailsOrWaits() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        rig.frame()
        rig.desk.open(201, "Maps", allowed: false)
        await rig.windowsChanged()
        await rig.finish(checking)
        #expect(rig.held > 0)
        rig.desk.close(201)
        rig.desk.open(203, "Music")
        let failed = await rig.survey { _ in false }
        #expect(failed.retryIn != nil)
        #expect(failed.released.isEmpty)
        #expect(rig.held == 0)
        #expect(rig.flow.gate.isClosed)
        let waiting = await rig.survey { _ in true }
        #expect(!waiting.filterChanged)
        #expect(waiting.released.isEmpty)
        #expect(rig.flow.gate.isClosed)
        rig.desk.pass(.seconds(1))
        let worked = await rig.survey { _ in true }
        #expect(worked.filterChanged)
        #expect(!rig.flow.gate.isClosed)
    }

    @Test func aCheckThatAnswersAfterAStopDoesNotCloseTheNextSession() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let found = rig.desk.found
        let answer = AsyncStream<Void>.makeStream()
        defer { answer.continuation.finish() }
        let checking = Task {
            await rig.source.use(found, for: rig.flow) { _ in
                let later = rig.desk.found
                rig.looks.withLock { $0 += 1 }
                for await _ in answer.stream {}
                return later
            }
        }
        try await waitUntil(within: 20) { rig.display.isChanging }
        rig.desk.open(201, "Maps", allowed: false)
        let looking = Task { await rig.windowsChanged() }
        try await waitUntil(within: 20) { rig.looks.withLock { $0 } == 1 }
        await rig.source.stop()
        await rig.flow.started(plan: rig.desk.found.plan, displays: [1])
        #expect(!rig.flow.gate.isClosed)
        answer.continuation.finish()
        await looking.value
        #expect(!rig.flow.gate.isClosed)
        #expect(rig.flow.ledger.snapshot.earlyHides == EarlyHides())
        await rig.finish(checking)
        #expect(!rig.flow.gate.isClosed)
    }

    @Test(arguments: [true, false]) func aClosedGateIsCheckedAgainWhileThePersonRests(
        _ namesWindows: Bool
    ) async throws {
        let rig = try await Rig(namesWindows: namesWindows)
        let tries = OSAllocatedUnfairLock(initialState: 0)
        let refresher = await rig.source.makeRefresher(for: rig.flow) { _, _ in
            tries.withLock { $0 += 1 }
            throw CancellationError()
        }
        await rig.source.refreshes(with: refresher)
        #expect(rig.held == 0)
        await rig.source.periodicRefresh(for: rig.flow, resting: true)
        #expect(tries.withLock { $0 } == 0)
        if namesWindows {
            let gate = rig.flow.gate
            #expect(gate.mustHide(since: rig.desk.time, generation: gate.generation))
        } else {
            rig.flow.gate.filterChanging()
        }
        #expect(rig.flow.gate.isClosed)
        for _ in 0..<3 { await rig.source.periodicRefresh(for: rig.flow, resting: true) }
        #expect(tries.withLock { $0 } == (namesWindows ? 3 : 0))
        await rig.source.stop()
    }

    @Test func afterAFailedChangeTheNextTryAsksAgain() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let failing = try await rig.changing()
        let late = try #require(rig.display.asked.first)
        await rig.finish(failing, false)
        let before = rig.held
        rig.answer(late)
        #expect(rig.held == before)
        await rig.step(after: .seconds(1))
        #expect(rig.display.asked.count == 1)
        let retrying = try await rig.changing()
        #expect(rig.display.events == [.picture, .change, .picture, .change])
        rig.answer(try #require(rig.display.asked.last))
        #expect(rig.held == before + 1)
        await rig.finish(retrying)
    }

    @Test func onlyTheDisplayWithTheNewWindowIsAskedAndItNeverWaitsForTheOther() async throws {
        let rig = try await Rig(displays: 2)
        rig.desk.open(201, "Maps", on: 2)
        let checking = try await rig.changing(0)
        #expect(rig.displays[0].asked.isEmpty)
        #expect(rig.displays[1].events == [.picture])
        let before = rig.held
        rig.answer(try #require(rig.displays[1].asked.first))
        #expect(rig.held == before + 1)
        await rig.finish(checking)
    }

    @Test func aSecondNewWindowDoesNotWaitForTheRunningChange() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        rig.desk.open(202, "Mail")
        await rig.windowsChanged()
        #expect(rig.looks.withLock { $0 } == 1)
        let ticket = try #require(rig.display.asked.last)
        #expect(ticket.windows.contains { $0.windowID == 202 })
        #expect(ticket.wanted?.plan.shownWindowIDs == [200, 201, 202])
        let before = rig.held
        rig.answer(ticket)
        #expect(rig.held == before + 1)
        #expect(rig.display.changes == 1)
        await rig.finish(checking)
        #expect(rig.display.changes == 1)
    }

    @Test func aTitleThatChangesRightAwayIsCheckedAgainDuringTheChange() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Loading")
        let checking = try await rig.changing()
        rig.desk.open(201, "Maps")
        await rig.step(after: .milliseconds(600))
        #expect(rig.looks.withLock { $0 } == 1)
        let ticket = try #require(rig.display.asked.last)
        #expect(ticket.windows.contains { $0.title == "Maps" })
        await rig.finish(checking)
    }

    enum Next: CaseIterable { case unchanged, adopted, widened, failed }

    @Test(arguments: Next.allCases)
    func aHeldPictureGoesWhenTheNextCheckRefusesItsWindow(_ next: Next) async throws {
        let rig = try await Rig()
        let checking = try await rig.holdPictureOfSecondWindow()
        rig.desk.open(202, "Mail", allowed: false)
        await rig.finish(checking)
        #expect(!rig.flow.gate.isClosed)
        #expect(rig.heldRequests == 1)
        switch next {
        case .unchanged: break
        case .adopted: rig.desk.open(200, "Docs again")
        case .widened, .failed: rig.desk.open(203, "Music")
        }
        rig.desk.pass(.milliseconds(100))
        let found = rig.desk.found
        let result = await rig.flow.surveyed(
            startedAt: rig.desk.time,
            plan: found.plan,
            displays: [1],
            listed: found.listed
        ) { _ in next != .failed }
        #expect(result.filterChanged == (next == .widened))
        #expect((result.retryIn != nil) == (next == .failed))
        #expect(result.released.allSatisfy { $0.fillTicket == nil })
        #expect(rig.heldRequests == 0)
    }

    @Test func aHeldPictureStaysWhenTheNextCheckStillAllowsItsWindow() async throws {
        let rig = try await Rig()
        let checking = try await rig.holdPictureOfSecondWindow()
        await rig.finish(checking)
        #expect(rig.heldRequests == 1)
        let released = await rig.release()
        #expect(released.contains { $0.fillTicket?.wanted != nil })
    }

    @Test func aHeldPictureGoesWhenItsWindowIsNoLongerListed() async throws {
        let rig = try await Rig()
        let checking = try await rig.holdPictureOfSecondWindow()
        rig.desk.close(202)
        await rig.finish(checking)
        #expect(await rig.release().allSatisfy { $0.fillTicket == nil })
        #expect(rig.heldRequests == 0)
    }

    @Test func theGateStaysClosedUntilTheNextCheckHasHiddenIt() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        rig.frame()
        rig.desk.open(201, "Maps", allowed: false)
        await rig.windowsChanged()
        #expect(rig.flow.gate.isClosed)
        await rig.finish(checking)
        #expect(rig.flow.gate.isClosed)
        let before = rig.held
        #expect(before == 1)
        rig.frame()
        #expect(rig.held == before)
        let failed = await rig.survey { _ in false }
        #expect(failed.released.isEmpty)
        #expect(rig.flow.gate.isClosed)
        rig.desk.pass(.seconds(1))
        let hidden = await rig.survey { _ in true }
        #expect(hidden.released.isEmpty)
        #expect(rig.held == 0)
        #expect(!rig.flow.gate.isClosed)
        #expect(rig.flow.ledger.snapshot.earlyHides == EarlyHides(closings: 1, pictures: before))
        rig.desk.pass(.seconds(1))
        rig.frame()
        #expect(rig.held == 0)
        rig.desk.pass(.milliseconds(1_100))
        rig.frame()
        #expect(rig.held == 1)
    }

    @Test func aHidingCountsEvenIfTheNextCheckNeedsNoChange() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        rig.frame()
        rig.desk.open(201, "Maps", allowed: false)
        await rig.windowsChanged()
        await rig.finish(checking)
        rig.desk.close(201)
        let dropped = rig.held
        #expect(dropped == 1)
        #expect(await rig.release().isEmpty)
        let counts = rig.flow.ledger.snapshot
        #expect(
            counts.earlyHides
                == EarlyHides(
                    closings: 1,
                    needless: 1,
                    pictures: dropped,
                    needlessPictures: dropped
                )
        )
        #expect(counts.lines.contains(counts.earlyHides.line))
        #expect(rig.display.changes == 1)
        #expect(rig.held == 0)
        #expect(!rig.flow.gate.isClosed)
        rig.desk.pass(.seconds(1))
        rig.frame()
        #expect(rig.held == 0)
        rig.desk.pass(.milliseconds(1_100))
        rig.frame()
        #expect(rig.held == 1)
    }

    @Test func aCheckStillRunningAtTheEndClosesTheGateToo() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let found = rig.desk.found
        let answer = AsyncStream<Void>.makeStream()
        defer { answer.continuation.finish() }
        let checking = Task {
            await rig.source.use(found, for: rig.flow) { _ in
                let later = rig.desk.found
                rig.looks.withLock { $0 += 1 }
                for await _ in answer.stream {}
                return later
            }
        }
        try await waitUntil(within: 20) { rig.display.isChanging }
        rig.answer(try #require(rig.display.asked.first))
        #expect(rig.heldRequests == 1)
        rig.desk.open(201, "Maps", allowed: false)
        let looking = Task { await rig.windowsChanged() }
        try await waitUntil(within: 20) { rig.looks.withLock { $0 } == 1 }
        rig.display.finish()
        try await waitUntil(within: 20) { await rig.flow.shownPlans[1] == found.plan }
        #expect(!rig.flow.gate.isClosed)
        answer.continuation.finish()
        await checking.value
        #expect(rig.flow.gate.isClosed)
        #expect(rig.heldRequests == 0)
        await looking.value
        #expect(await rig.release().isEmpty)
        #expect(!rig.flow.gate.isClosed)
    }

    @Test func onlyRequestedPicturesGoWhenTheStreamNeverShowedTheWindow() async throws {
        let rig = try await Rig()
        let checking = try await rig.holdPictureOfSecondWindow()
        rig.frame()
        let before = rig.held
        rig.desk.open(202, "Mail", allowed: false)
        await rig.windowsChanged()
        #expect(!rig.flow.gate.isClosed)
        #expect(rig.heldRequests == 0)
        #expect(rig.held == before - 1)
        let asked = rig.display.asked.count
        await rig.step(after: .seconds(3))
        #expect(rig.display.asked.count == asked)
        await rig.finish(checking)
        #expect(!rig.flow.gate.isClosed)
        let released = await rig.release()
        #expect(!released.isEmpty)
        #expect(released.allSatisfy { $0.fillTicket == nil })
    }

    @Test func aCheckStillRunningWhenTheChangeEndsGetsItsOwnTimeLimit() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let found = rig.desk.found
        let late = Task { _ = try? await Task.sleep(for: .seconds(600)) }
        let answer = AsyncStream<Void>.makeStream()
        defer { answer.continuation.finish() }
        let checking = Task {
            await rig.source.use(found, for: rig.flow, late: late) { _ in
                rig.looks.withLock { $0 += 1 }
                for await _ in answer.stream {}
                return nil
            }
        }
        try await waitUntil(within: 20) { rig.display.isChanging }
        let looking = Task { await rig.windowsChanged() }
        try await waitUntil(within: 20) { rig.looks.withLock { $0 } == 1 }
        #expect(!late.isCancelled)
        rig.display.finish()
        try await waitUntil(within: 20) { late.isCancelled }
        #expect(late.isCancelled)
        answer.continuation.finish()
        await checking.value
        await looking.value
        #expect(rig.flow.wanted.current == nil)
        #expect(await rig.source.newWindows == nil)
    }

    @Test func aWindowThatClosesMeanwhileHidesNothing() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        rig.desk.open(202, "Mail")
        let checking = try await rig.changing()
        rig.desk.close(202)
        await rig.windowsChanged()
        #expect(!rig.flow.gate.isClosed)
        #expect(rig.display.asked.last?.wanted?.plan.shownWindowIDs == [200, 201])
        await rig.finish(checking)
    }

    @Test func aChangeThatHidesSomethingGoesFirst() async throws {
        let rig = try await Rig()
        rig.desk.open(200, "Docs", allowed: false)
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        #expect(rig.display.events == [.change])
        #expect(rig.flow.gate.isClosed)
        await rig.finish(checking)
    }

    @Test func aRequestedPictureIsJudgedByWhatItsOwnFilterShows() async throws {
        let rig = try await Rig(displays: 2)
        let second = try #require(places[2])
        rig.desk.open(201, "Maps", at: second)
        let checking = try await rig.changing(0)
        #expect(rig.flow.fillTicket(onDisplay: 2, at: second)?.sight == .nothing)
        let ticket = try #require(rig.displays[1].asked.first)
        #expect(ticket.sight == .something)
        rig.answer(ticket)
        await rig.finish(checking)
        let released = await rig.release().filter { $0.fillTicket == ticket }
        #expect(released.map(\.hasNothingToSee) == [false])
    }

    private func keeps(_ picture: ScreenFrame) async throws -> Bool {
        let recorder = FrameRecorder(
            context: try VisualTestFolder().context,
            source: FakeFrameSource(),
            frontWindow: FakeFrontWindow()
        )
        try await recorder.start()
        await recorder.handle(CheckedFrame(frame: picture))
        let kept = await recorder.frameCounts().kept == 1
        let drops = await recorder.ledger.snapshot.drops
        #expect(drops == (kept ? [:] : [.nothingToSee: 1]))
        await recorder.stop()
        return kept
    }

    @Test func aBlackWindowThatItsFilterShowsIsKept() async throws {
        let rig = try await Rig(displays: 2)
        rig.desk.open(201, "Maps", at: places[2])
        let checking = try await rig.changing(0)
        let ticket = try #require(rig.displays[1].asked.first)
        let black: CVPixelBuffer = try #require(blackPixels())
        rig.frame(on: 2, ticket: ticket, pixels: black)
        await rig.finish(checking)
        let picture = try #require(await rig.release().first { $0.fillTicket == ticket })
        #expect(PixelBuffers.isBlack(picture.pixelBuffer))
        #expect(try await keeps(picture))
    }

    @Test func aPictureWhoseFilterShowsNothingIsNeitherAskedForNorSaved() async throws {
        let rig = try await Rig()
        let screen = try #require(places[1])
        rig.desk.close(200)
        rig.desk.open(201, "Maps", at: CGRect(x: 10, y: 10, width: 60, height: 60))
        rig.desk.open(202, "Bank", at: screen, allowed: false)
        let checking = try await rig.changing()
        await rig.step(after: .seconds(3))
        #expect(rig.display.events == [.change])
        #expect(rig.looks.withLock { $0 } == 0)
        let check = try #require(rig.flow.wanted.current)
        var ticket = try #require(
            rig.flow.gate.ticket(
                onDisplay: 1,
                at: screen,
                requestedAt: rig.desk.time,
                wanting: check.plan
            )
        )
        ticket.wanted = check
        #expect(ticket.windows.map(\.windowID) == [201])
        #expect(ticket.sight == .nothing)
        let black: CVPixelBuffer = try #require(blackPixels())
        rig.frame(ticket: ticket, pixels: black)
        #expect(rig.heldRequests == 1)
        await rig.finish(checking)
        let picture = try #require(await rig.release().first { $0.fillTicket == ticket })
        #expect(try await !keeps(picture))
    }

    private func refusesToAsk(_ rig: Rig) throws -> Bool {
        let check = try #require(rig.flow.wanted.current)
        guard case .needsCheck = rig.flow.newWindowPicture(on: 1, with: check, showing: [201])
        else { return false }
        return true
    }

    @Test(arguments: [
        ("Maps", "Maps 🔊"), ("Maps 🔊", "Maps"), ("Maps 🔊", "Maps 🔇"),
        ("Maps", "Maps 🔴"), ("Maps", "Bank 🔊"),
    ])
    func aTitleThatChangesIsCheckedAgainEvenIfOnlyItsSoundSignDid(
        _ before: String,
        _ after: String
    ) async throws {
        let rig = try await Rig()
        rig.desk.open(201, before)
        let checking = try await rig.changing()
        let first = try #require(rig.display.asked.first)
        #expect(try !refusesToAsk(rig))
        rig.desk.open(201, after)
        rig.answer(first)
        #expect(rig.heldRequests == 0)
        #expect(try refusesToAsk(rig))
        await rig.step()
        #expect(rig.looks.withLock { $0 } == 1)
        #expect(rig.display.asked.count == 2)
        let second = try #require(rig.display.asked.last)
        #expect(second.wanted != first.wanted)
        #expect(second.windows.contains { $0.windowID == 201 && $0.title == after })
        rig.answer(second)
        #expect(rig.heldRequests == 1)
        await rig.finish(checking)
        let requested = await rig.release().compactMap(\.fillTicket)
        #expect(requested == [second])
    }

    @Test(arguments: [("Maps", "Maps 🔊"), ("Maps 🔊", "Maps"), ("Maps 🔊", "Maps 🔇")])
    func aSoundSignThatChangesOnAnExcludedWindowMeansNoPicture(
        _ before: String,
        _ after: String
    ) async throws {
        let rig = try await Rig()
        rig.desk.open(201, before)
        let checking = try await rig.changing()
        let ticket = try #require(rig.display.asked.first)
        rig.desk.open(201, after, allowed: false)
        rig.answer(ticket)
        #expect(rig.heldRequests == 0)
        #expect(try refusesToAsk(rig))
        await rig.step()
        #expect(rig.looks.withLock { $0 } == 1)
        #expect(rig.flow.gate.isClosed)
        #expect(rig.display.asked == [ticket])
        await rig.finish(checking)
        #expect(await rig.release().isEmpty)
        #expect(rig.heldRequests == 0)
    }

    @Test func aFailedExtraCheckIsTriedAgain() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let found = rig.desk.found
        let checking = Task {
            await rig.source.use(found, for: rig.flow) { _ in
                let look = rig.looks.withLock {
                    $0 += 1
                    return $0
                }
                return look <= 2 ? nil : rig.desk.found
            }
        }
        try await waitUntil(within: 20) { rig.display.isChanging }
        rig.desk.open(202, "Mail")
        await rig.windowsChanged()
        #expect(rig.looks.withLock { $0 } == 1)
        await rig.step(after: .milliseconds(100))
        #expect(rig.looks.withLock { $0 } == 1)
        await rig.step()
        #expect(rig.looks.withLock { $0 } == 2)
        #expect(rig.display.asked.allSatisfy { !$0.windows.contains { $0.windowID == 202 } })
        await rig.step()
        #expect(rig.looks.withLock { $0 } == 3)
        let ticket = try #require(rig.display.asked.last)
        #expect(ticket.windows.contains { $0.windowID == 202 })
        await rig.step(after: .seconds(3))
        #expect(rig.looks.withLock { $0 } == 3)
        await rig.finish(checking)
    }

    @Test func anOlderPictureNeverComesAfterANewerOne() async throws {
        let rig = try await Rig()
        rig.desk.open(201, "Maps")
        let checking = try await rig.changing()
        let ticket = try #require(rig.display.asked.first)
        var keeper = FrameKeeper(maxFramesPerSecond: 1)
        var kept: [Date] = []
        var newer = squareFrame(x: 10, at: 10.02)
        var older = squareFrame(x: 150, at: 10)
        rig.desk.pass(.milliseconds(20))
        newer.heldAt = rig.desk.time
        _ = rig.flow.arrived(newer, onDisplayAt: places[1] ?? .zero)
        rig.desk.pass(.milliseconds(15))
        older.heldAt = rig.desk.time
        older.origin = .snapshot
        older.fillTicket = ticket
        _ = rig.flow.arrived(older, onDisplayAt: places[1] ?? .zero)
        await rig.finish(checking)
        for frame in await rig.release() where frame.capturedAt >= moment(10) {
            let thumbnail = try #require(LumaThumbnail(pixelBuffer: frame.pixelBuffer))
            let requested = frame.origin == .snapshot
            guard
                keeper.shouldKeep(
                    changed: keeper.changedFraction(thumbnail, displayID: 1),
                    displayID: 1,
                    at: frame.capturedAt,
                    requested: requested
                )
            else { continue }
            keeper.markKept(thumbnail, displayID: 1, at: frame.capturedAt, requested: requested)
            kept.append(frame.capturedAt)
        }
        #expect(!kept.isEmpty)
        #expect(kept == kept.sorted())
    }

    @Test(arguments: [true, false]) func withTheSwitchOffNothingIsAskedForOrCheckedMore(
        _ hides: Bool
    ) async throws {
        let rig = try await Rig(namesWindows: false)
        if hides {
            rig.desk.open(201, "Bank", allowed: false)
        } else {
            rig.desk.open(201, "Maps")
            rig.desk.start(app: 14)
        }
        let checking = try await rig.changing()
        #expect(rig.flow.gate.isClosed == hides)
        #expect(await rig.source.newWindows == nil)
        #expect(rig.flow.wanted.current == nil)
        rig.desk.open(202, "Mail")
        await rig.windowsChanged()
        await rig.step(after: .seconds(5))
        await rig.finish(checking)
        #expect(rig.display.events == [.change])
        #expect(rig.display.otherRequests == 0)
        #expect(rig.looks.withLock { $0 } == 0)
        #expect(rig.flow.ledger.snapshot.askedFor == 0)
        #expect(!rig.flow.ledger.snapshot.lines.contains { $0.contains("closed early") })
    }

    @Test func withTheSwitchOffANewBrowserWindowStillNeedsNoChange() async throws {
        let rig = try await Rig(namesWindows: false)
        rig.desk.open(201, "Maps")
        await rig.check().value
        #expect(rig.display.events == [])
        #expect(rig.looks.withLock { $0 } == 0)
        #expect(rig.flow.ledger.snapshot.askedFor == 0)
    }
}

@Test func whatCountsAsOnlyAdding() {
    let desk = Desk(namesWindows: true)
    desk.open(200, "Docs")
    let before = desk.found.plan
    desk.open(201, "Maps")
    let both = desk.found
    #expect(both.plan.difference(from: before, listed: both.listed) == .onlyAdds)
    #expect(before.difference(from: both.plan, listed: both.listed) == .hides)
    #expect(before.difference(from: both.plan, listed: [:]) == .hides)
    #expect(before.difference(from: both.plan, listed: [200: 12]) == .onlyAdds)

    var taken = both.plan
    taken.windowByWindow = [12, 13]
    taken.shownWindows[201] = 13
    #expect(taken.difference(from: both.plan, listed: both.listed) == .hides)

    var asApp = both.plan
    asApp.windowByWindow = []
    asApp.shownWindows = [:]
    #expect(asApp.difference(from: both.plan, listed: both.listed) == .hides)
    #expect(both.plan.difference(from: asApp, listed: both.listed) == .hides)

    var leftOut = both.plan
    leftOut.exceptedWindowIDs = [900]
    #expect(leftOut.difference(from: both.plan, listed: both.listed) == .hides)
}

@Test func aPictureCheckedAfterAWindowAppearedNeedNotWaitForTheChange() {
    let start = ContinuousClock.now
    var hold = FrameHold<Int>(maxItems: 10)
    hold.windowAppeared(at: start)
    let checked = start + .milliseconds(100)
    let taken = start + .milliseconds(400)
    #expect(!hold.accepts(from: taken))
    #expect(hold.accepts(from: taken, checkedFrom: checked))
    #expect(!hold.accepts(from: taken, checkedFrom: start))
    let kept = [
        hold.add(1, capturedAt: taken),
        hold.add(2, capturedAt: taken, checkedFrom: start),
        hold.add(3, capturedAt: taken, checkedFrom: checked),
    ]
    #expect(kept == [false, false, true])
    let applied = start + .seconds(4)
    let early = hold.surveyFinished(startedAt: checked, appliedAt: applied, tightened: false)
    #expect(early == [])
    #expect(hold.count == 1)
    let next = applied + .seconds(1)
    let later = hold.surveyFinished(startedAt: next, appliedAt: nil, tightened: false)
    #expect(later == [3])
}

@Test func aLaterWindowOrAHidingChangeStillDropsThatPicture() {
    let start = ContinuousClock.now
    for hides in [true, false] {
        var hold = FrameHold<Int>(maxItems: 10)
        hold.windowAppeared(at: start)
        let checked = start + .milliseconds(100)
        let taken = start + .milliseconds(400)
        let kept = hold.add(1, capturedAt: taken, checkedFrom: checked)
        #expect(kept)
        if hides {
            let later = start + .seconds(1)
            _ = hold.surveyFinished(startedAt: later, appliedAt: later, tightened: true)
        } else {
            hold.windowAppeared(at: start + .milliseconds(500))
        }
        #expect(hold.count == 0)
    }
}
