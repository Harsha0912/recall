import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private func desk() async -> NamedDesk {
    let world = WindowWorld()
    world.opens(1, of: 10, title: "Notes")
    world.opens(2, of: 20, title: "Docs")
    let desk = NamedDesk(world, keepsWay: true)
    await desk.start()
    #expect(desk[1].isWindowByWindow && !desk.childWindows)
    #expect(desk.isOpen())
    return desk
}

@Test func aSheetOfACheckedWindowStaysOutUntilItIsChecked() async throws {
    let desk = await desk()
    desk.world.opens(3, of: 20, page: .unread, attachedTo: 2)
    let sheet = try #require(desk.world[3])
    #expect(desk.world.isPictured(3, sheet, by: desk[1], childWindows: true))
    #expect(!desk.shows(3))
    #expect(desk.isOpen())
    #expect(desk.filter()?.hides(windowID: 3, processID: 20) == true)
    await desk.survey()
    #expect(desk.updates.isEmpty)
    #expect(!desk.shows(3))
}

@Test func aSheetOfAnyOtherAppIsShownWithItsWindow() async {
    let desk = await desk()
    desk.world.opens(3, of: 10, attachedTo: 1)
    #expect(desk.shows(3))
    #expect(!desk.isOpen())
    await desk.survey()
    #expect(desk.isOpen())
    #expect(desk.updates.isEmpty)
}

@Test func aHiddenWindowWithASheetIsNeverInAnOpenPictureWhileStreamsStartOver() async throws {
    let desk = await desk()
    desk.world.opens(3, of: 10, title: "Private Browsing")
    desk.world.opens(4, of: 10, attachedTo: 3)
    let sheet = try #require(desk.world[4])
    let hiding = desk.plan(of: desk.world.survey()).contents
    #expect(hiding.exceptions == [3])
    #expect(desk.world.isPictured(4, sheet, by: hiding, childWindows: false))
    #expect(!desk.isOpen())
    for check in 1...3 {
        #expect(desk.starts == 1)
        let result = await desk.survey()
        #expect(result.retryIn != nil)
        #expect(desk.updates.isEmpty)
        if check < 3 { #expect(!desk.isOpen()) }
    }
    #expect(desk.starts == 2)
    #expect(desk.childWindows && !desk[1].isWindowByWindow)
    #expect(!desk.shows(3) && !desk.shows(4))
    #expect(desk.shows(1) && desk.shows(2))
    #expect(desk.isOpen())

    desk.world[3] = nil
    await desk.survey()
    #expect(desk.starts == 2)
    await desk.survey(after: .seconds(119))
    #expect(desk.starts == 2)
    await desk.survey(after: .seconds(1))
    #expect(desk.starts == 3)
    #expect(!desk.childWindows && desk[1].isWindowByWindow)
    #expect(desk.isOpen())
}

@Test func aWindowThatIsOnlyHiddenForAMomentStartsNothingOver() async {
    let desk = await desk()
    desk.world.opens(3, of: 10, title: "Private Browsing")
    await desk.survey()
    #expect(!desk.isOpen())
    desk.world.goes(3, to: .allowed, title: "Notes")
    let result = await desk.survey()
    #expect(result.retryIn == nil)
    #expect(desk.starts == 1)
    #expect(desk.updates.map(\.wasOpen) == [false, false])
    #expect(desk.isOpen())
    desk.arrives()
    #expect(desk.ledger.snapshot.drops[.settle] == 1)
}

@Test func aFailedChangeThatMacOSMakesLaterIsAlreadyCounted() async throws {
    let desk = await desk()
    desk.world.opens(3, of: 20)
    let failed = await desk.survey { _ in .failsThenChanges }
    #expect(failed.retryIn != nil)
    #expect(!desk.shows(3))
    let before = try #require(desk.filter())
    #expect(!before.hides(windowID: 3, processID: 20))
    #expect(before.mayLack(windowID: 3, processID: 20))
    desk.makesLateChanges()
    #expect(desk.shows(3))
    #expect(desk.filter() == before)
    desk.world.goes(3, to: .excluded)
    #expect(!desk.isOpen())
    await desk.survey()
    #expect(desk.updates.map(\.wasOpen) == [true, true, false, false])
    #expect(!desk.shows(3))
    #expect(desk.isOpen())
}

@Test func aRemovalThatFailsAndHappensLaterKeepsTheGateClosed() async {
    let desk = await desk()
    desk.world.goes(2, to: .excluded)
    let failed = await desk.survey { _ in .failsThenChanges }
    #expect(failed.retryIn != nil)
    #expect(desk.shows(2) && !desk.isOpen())
    desk.makesLateChanges()
    #expect(!desk.shows(2) && !desk.isOpen())
    await desk.survey()
    #expect(desk.isOpen())
    #expect(desk.updates.allSatisfy { !$0.wasOpen })
}
