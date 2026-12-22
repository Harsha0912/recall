import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit
import Testing

@testable import RecallScreen

private func desk() async -> NamedDesk {
    let world = WindowWorld()
    world.opens(1, of: 10, title: "Notes")
    world.opens(2, of: 20, title: "Docs")
    let desk = NamedDesk(world)
    let first = await desk.start()
    #expect(first.windowByWindow == [20, 21])
    #expect(desk.shows(1) && desk.shows(2))
    #expect(desk.isOpen())
    return desk
}

@Test func aSmallBrowserWindowCostsNoChangeAndNoPicture() async {
    let desk = await desk()
    desk.arrives()
    desk.world.opens(3, of: 20, page: .unread)
    desk.flow.windowAppeared(at: desk.world.time, of: 20)
    #expect(!desk.shows(3))
    #expect(desk.isOpen())
    #expect(!desk.arrives())
    let opened = await desk.survey()
    #expect(opened.released.count == 2)
    desk.world[3] = nil
    desk.arrives()
    let closed = await desk.survey()
    #expect(closed.released.count == 1)
    #expect(desk.updates.isEmpty)
    #expect(desk.ledger.snapshot.dropped == 0)
}

@Test func aNewWindowOfAnyOtherAppStillHoldsPicturesBack() async {
    let desk = await desk()
    desk.arrives()
    desk.world.opens(3, of: 10)
    desk.flow.windowAppeared(at: desk.world.time, of: 10)
    #expect(!desk.isOpen())
    #expect(desk.arrives())
    #expect(desk.ledger.snapshot.drops[.windowAppeared] == 1)
    let released = await desk.survey().released
    #expect(released.isEmpty)
    #expect(desk.isOpen())
}

@Test(arguments: [WindowWorld.Page.excluded, .unread])
func aCheckedWindowThatMayNoLongerShowIsRefusedUntilItIsGone(page: WindowWorld.Page) async {
    let desk = await desk()
    desk.world.goes(2, to: page)
    #expect(!desk.isOpen())
    let result = await desk.survey()
    #expect(result.filterChanged)
    #expect(desk.updates.map(\.wasOpen) == [false, false])
    #expect(!desk.shows(2))
    desk.arrives()
    #expect(desk.ledger.snapshot.drops[.settle] == 1)
    desk.world.pass(.seconds(3))
    desk.arrives()
    #expect(await desk.survey(after: .seconds(1)).released.count == 1)
}

@Test(arguments: ["", "Private Browsing"])
func aCheckedWindowThatLosesItsTitleOrTurnsPrivateIsTakenOut(title: String) async {
    let desk = await desk()
    desk.world.goes(2, to: .allowed, title: title)
    #expect(!desk.isOpen())
    await desk.survey()
    #expect(!desk.shows(2))
    #expect(desk.updates.map(\.wasOpen) == [false, false])
}

@Test func aFailedRemovalOnOneDisplayKeepsBothClosed() async {
    let desk = await desk()
    desk.world.goes(2, to: .excluded)
    let failed = await desk.survey { $0 == 1 ? .fails : .works }
    #expect(failed.retryIn == .milliseconds(500))
    #expect(desk.shows(2, on: 1) && !desk.shows(2, on: 2))
    #expect(!desk.isOpen(1) && !desk.isOpen(2))
    desk.world.goes(2, to: .allowed)
    let again = await desk.survey { _ in .fails }
    #expect(again.retryIn != nil)
    #expect(!desk.isOpen(1) && !desk.isOpen(2))
    let fixed = await desk.survey()
    #expect(fixed.retryIn == nil)
    #expect(desk.updates.allSatisfy { !$0.wasOpen })
    #expect(desk.isOpen(1) && desk.isOpen(2))
    desk.arrives()
    #expect(desk.ledger.snapshot.drops[.settle] == 1)
}

@Test func aFailedChangeThatMacOSMadeAnywayIsCountedAsInUse() async {
    let desk = await desk()
    desk.world.opens(3, of: 20)
    let failed = await desk.survey { _ in .failsButChanges }
    #expect(failed.retryIn != nil)
    #expect(desk.shows(3))
    #expect(desk.isOpen())
    desk.world.goes(3, to: .excluded)
    #expect(!desk.isOpen())
    let hidden = await desk.survey()
    #expect(hidden.filterChanged)
    #expect(desk.updates.map(\.wasOpen) == [true, true, false, false])
    #expect(!desk.shows(3))
}

@Test func aNewCheckedWindowIsOnlyCountedAsShownOnceItSurelyIs() async throws {
    let desk = await desk()
    desk.world.opens(3, of: 20)
    let before = try #require(desk.filter())
    #expect(before.hides(windowID: 3, processID: 20))
    #expect(!before.mayLack(windowID: 2, processID: 20))
    await desk.survey { display in
        guard display == 1 else { return .works }
        let filter = desk.filter()
        #expect(filter?.hides(windowID: 3, processID: 20) == false)
        #expect(filter?.mayLack(windowID: 3, processID: 20) == true)
        #expect(filter?.mayLack(windowID: 2, processID: 20) == false)
        return .works
    }
    #expect(desk.updates.map(\.wasOpen) == [true, true])
    let settling = try #require(desk.filter())
    #expect(settling.mayLack(windowID: 3, processID: 20))
    desk.world.pass(.seconds(2))
    let settled = try #require(desk.filter())
    #expect(!settled.mayLack(windowID: 3, processID: 20))
    #expect(!settled.hides(windowID: 3, processID: 20))
}

@Test func aClosedCheckedWindowNeedsNoChange() async {
    let desk = await desk()
    desk.world.opens(3, of: 20)
    await desk.survey()
    desk.world[3] = nil
    let closed = await desk.survey()
    #expect(!closed.filterChanged)
    #expect(desk.updates.count == 2)
    #expect(desk[1].exceptions == [2, 3])
    #expect(desk.isOpen())
}

@Test(arguments: [Int32(10), 20, 21, 30])
func aReusedNumberIsNotTheCheckedWindow(owner: Int32) async {
    let desk = await desk()
    desk.world[2] = nil
    await desk.survey()
    #expect(desk.updates.isEmpty)
    desk.world.opens(2, of: owner, page: .unread)
    #expect(desk.shows(2) == (owner != 10))
    #expect(desk.isOpen() == (owner == 10))
    await desk.survey()
    #expect(desk.updates.map(\.wasOpen) == [false, false])
    #expect(desk[1].exceptions == [])
    #expect(desk.shows(2) == (owner == 10))
}

@Test func anEmptyOrShortListTakesTheWindowOut() async {
    for missing: Set<Int32> in [[10, 11, 20, 21, 30], [20]] {
        let desk = await desk()
        await desk.survey(missing: missing)
        #expect(desk.updates.map(\.wasOpen) == [false, false])
        #expect(!desk.shows(2))
        await desk.survey()
        #expect(desk.shows(1) && desk.shows(2))
        #expect(desk.isOpen())
    }
}

@Test func withoutAListOfWindowsNoPictureIsAllowed() async {
    let desk = await desk()
    desk.world[1] = nil
    desk.world[2] = nil
    #expect(!desk.isOpen())
}

@Test func aWindowThatIsAwayIsNotCheckedSoItIsNotNamed() async {
    let desk = await desk()
    desk.world[2]?.isOnScreen = false
    await desk.survey()
    #expect(desk.updates.map(\.wasOpen) == [false, false])
    #expect(!desk.shows(2))
    desk.world[2]?.isOnScreen = true
    #expect(desk.isOpen())
    await desk.survey()
    #expect(desk.shows(2))
}

@Test func quittingAndReopeningABrowserStartsClean() async {
    let desk = await desk()
    desk.world[2] = nil
    await desk.survey(running: [10, 11, 30])
    #expect(desk.updates.map(\.wasOpen) == [false, false])
    #expect(desk[1].exceptions == [])
    desk.world.opens(4, of: 20, page: .unread)
    #expect(desk.isOpen())
    await desk.survey()
    #expect(!desk.shows(4))
    #expect(desk.isOpen())
}

@Test func goingToTheOtherWayAndBackClosesTheGateFirst() async {
    let desk = await desk()
    desk.world.opens(3, of: 10, title: "Private Browsing")
    #expect(!desk.isOpen())
    await desk.survey()
    #expect(!desk[1].isWindowByWindow)
    #expect(desk[1].apps == [10, 11, 20, 21])
    #expect(desk[1].exceptions == [3])
    #expect(desk.isOpen())
    desk.world[3] = nil
    await desk.survey()
    #expect(desk[1].isWindowByWindow)
    #expect(desk.updates.map(\.wasOpen) == [false, false, false, false])
    #expect(desk.isOpen())
}

@Test func aSwitchTurnedOffGoesBackToTheOldFilter() async {
    let desk = await desk()
    desk.switched(on: false)
    await desk.survey()
    #expect(!desk[1].isWindowByWindow)
    #expect(desk.updates.map(\.wasOpen) == [false, false])
    #expect(desk.isOpen())
}

@Test func aWindowThatIsNotInThePictureIsNotTheFrontWindow() async throws {
    let desk = await desk()
    desk.world.opens(0, of: 20, page: .unread)
    let filter = try #require(desk.filter())
    #expect(filter.hides(windowID: 0, processID: 20))
    let list = desk.world.onScreen.filter { $0.processID == 20 }
    #expect(FrontWindowJudge.frontWindow(in: list, ownProcessID: 1)?.windowID == 0)
    #expect(FrontWindowJudge.frontWindow(in: list, ownProcessID: 1, filter: filter)?.windowID == 2)
}

@Test func aPictureThatMayLackTheFrontWindowIsNotKeptForReading() async throws {
    let desk = await desk()
    let front = OnScreenWindow(
        windowID: 3,
        processID: 20,
        title: "Page",
        frame: CGRect(x: 100, y: 100, width: 400, height: 300)
    )
    func kept(_ filter: FilterInEffect) throws -> Int {
        let recent = RecentFrames()
        var frame = squareFrame(x: 10, at: 1)
        frame.filter = filter
        frame.front = FrameFront(
            windowID: front.windowID,
            place: WindowPlace(processID: 20, frame: front.frame, title: front.title),
            display: try #require(WindowWorld.screens[1])
        )
        recent.keep(frame)
        return recent.keptCount
    }
    desk.world.opens(3, of: 20)
    #expect(try kept(#require(desk.filter())) == 0)
    await desk.survey()
    #expect(try kept(#require(desk.filter())) == 0)
    desk.world.pass(.seconds(2))
    #expect(try kept(#require(desk.filter())) == 1)
}

@Test func onlyTheNewWayLeavesAttachedWindowsOut() {
    let settings = FrameSourceSettings(
        resolutionScale: 1,
        maxFramesPerSecond: 1,
        exclusions: .defaults
    )
    let before = DisplayStream.configuration(width: 100, height: 100, settings: settings)
    let named = DisplayStream.configuration(
        width: 100,
        height: 100,
        settings: settings,
        childWindows: false
    )
    guard #available(macOS 14.2, *) else { return }
    #expect(before.includeChildWindows)
    #expect(!named.includeChildWindows)
}

@Test func aStreamOnlyTakesAFilterThatFitsIt() async {
    let desk = await desk()
    let named = desk.plan(of: desk.world.survey())
    #expect(named.fits(childWindows: false) && !named.fits(childWindows: true))
    desk.world.opens(3, of: 10, title: "Private Browsing")
    let hiding = desk.plan(of: desk.world.survey())
    #expect(!hiding.fits(childWindows: false) && hiding.fits(childWindows: true))
    #expect(!hiding.couldNameWindows(owners: desk.world.survey().owners))
    desk.world[3] = nil
    desk.switched(on: false)
    let before = desk.plan(of: desk.world.survey())
    #expect(before.couldNameWindows(owners: desk.world.survey().owners))
    let noBrowser = desk.plan(of: desk.world.survey(running: [10]))
    #expect(noBrowser.fits(childWindows: false) && noBrowser.fits(childWindows: true))
}
