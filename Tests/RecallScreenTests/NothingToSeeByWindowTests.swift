import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

private let display = CGRect(x: 0, y: 0, width: 1_000, height: 700)
private let small = CGRect(x: 100, y: 100, width: 400, height: 300)

private func window(_ id: UInt32, of owner: Int32, at frame: CGRect = display) -> OnScreenWindow {
    OnScreenWindow(windowID: id, processID: owner, title: "Page", frame: frame)
}

private func plan(naming windows: [UInt32: Int32]) -> CaptureFilterPlan {
    var plan = CaptureFilterPlan(includedProcessIDs: [10, 20], exceptedWindowIDs: [])
    plan.browserProcessIDs = [20]
    plan.windowByWindow = [20]
    plan.shownWindows = windows
    return plan
}

private func seesNothing(_ windows: [OnScreenWindow], naming named: [UInt32: Int32]) -> Bool {
    ShownFilter(plan(naming: named)).hasNothingToSee(among: windows, on: display)
}

@Test func aCheckedPageInFrontIsSomethingToSee() {
    #expect(!seesNothing([window(2, of: 20)], naming: [2: 20]))
    #expect(!seesNothing([window(3, of: 20), window(2, of: 20)], naming: [2: 20]))
}

@Test func anUncheckedPageIsNothingToSeeOnlyWhenItCoversTheDisplay() {
    #expect(seesNothing([window(3, of: 20)], naming: [2: 20]))
    #expect(!seesNothing([window(3, of: 20, at: small)], naming: [2: 20]))
    #expect(!seesNothing([window(3, of: 20), window(1, of: 10, at: small)], naming: [:]))
}

@Test func anAppTheFilterDoesNotKnowStillCounts() {
    #expect(seesNothing([window(9, of: 99, at: small)], naming: [2: 20]))
}

@Test func aNumberTakenOverByAListedAppIsNotSeen() {
    #expect(seesNothing([window(2, of: 10)], naming: [2: 20]))
}

private func desk(keepsWay: Bool = false) async -> NamedDesk {
    let world = WindowWorld()
    world.opens(2, of: 20, title: "Docs")
    let desk = NamedDesk(world, keepsWay: keepsWay)
    await desk.start()
    #expect(desk[1].isWindowByWindow)
    return desk
}

@Test func picturesOfACheckedPageAreKeptWithPopUpsAroundIt() async {
    let desk = await desk()
    desk.arrives()
    desk.world.opens(3, of: 20, page: .unread)
    desk.arrives()
    let released = await desk.survey().released
    #expect(released.map(\.hasNothingToSee) == [false, false])
    #expect(desk.updates.isEmpty)
}

@Test func aPageIsSomethingToSeeOnlyOnceTheFilterShowsIt() async throws {
    let desk = await desk()
    desk.world[2] = nil
    desk.world.opens(3, of: 20)
    desk.world[3]?.frame = display
    desk.arrives()
    let missing = await desk.survey { _ in
        #expect(desk.sight() == .unsure)
        return .works
    }
    #expect(missing.released.map(\.hasNothingToSee) == [true])
    #expect(desk.shows(3))
    desk.world.pass(.seconds(3))
    #expect(desk.sight() == .something)
}

@Test func aPageStaysSomethingToSeeWhenStreamsStartOver() async {
    let desk = await desk(keepsWay: true)
    desk.world.opens(3, of: 10, title: "Private Browsing")
    for _ in 1...3 { await desk.survey() }
    #expect(desk.starts == 2 && !desk[1].isWindowByWindow)
    #expect(desk.sight() == .something)
    desk.world[2] = nil
    desk.world[3]?.frame = display
    #expect(desk.sight() == .nothing)
}

extension NamedDesk {
    fileprivate func sight() -> Sight? {
        flow.fillTicket(onDisplay: 1, at: display)?.sight
    }
}
