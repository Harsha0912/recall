import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private struct TitledWindow: WindowAddressSource {
    let frame: CGRect?
    let title: String?

    func address() -> String? { "https://allowed.test" }
}

private let chrome = "com.google.Chrome"

private func desk(isOn: Bool = true, browser: String = chrome) async -> NamedDesk {
    let world = WindowWorld(browser: browser)
    world.opens(2, of: 20, title: "Docs")
    let desk = NamedDesk(world)
    desk.switched(on: isOn)
    await desk.start()
    #expect(desk.isOpen())
    return desk
}

private func front(_ desk: NamedDesk, for frame: ScreenFrame) -> FrontWindowVerdict {
    FrontWindowJudge.verdict(
        windows: desk.world.onScreen,
        ownProcessID: WindowWorld.ownProcessID,
        filter: frame.filter,
        exclusions: WindowWorld.exclusions,
        unreadAddress: .leaveOut,
        app: { FrontApp(processID: $0, bundleID: chrome, isBrowser: true) },
        read: { _, window in
            FrontWindowRead(title: window.title, page: .address("https://allowed.test"))
        },
        arrived: frame.arrivedFront
    )
}

@Test(arguments: [("Docs", "Docs 🔊"), ("Docs 🔊", "Docs"), ("Docs 🔊", "Docs 🔇")])
func aWindowWhoseSoundStartsOrStopsStaysChecked(before: String, after: String) async throws {
    let desk = await desk()
    desk.world.goes(2, to: .allowed, title: before)
    await desk.survey()
    #expect(desk.updates.isEmpty)
    desk.arrives()
    let screen = try #require(WindowWorld.screens[1])
    let ticket = try #require(desk.flow.fillTicket(onDisplay: 1, at: screen))

    desk.world.goes(2, to: .allowed, title: after)
    #expect(desk.isOpen())
    #expect(!desk.arrives())
    let later = try #require(desk.flow.fillTicket(onDisplay: 1, at: screen))
    #expect(later.windows == ticket.windows)
    #expect(later.front == ticket.front)

    let result = await desk.survey()
    #expect(!result.filterChanged)
    #expect(result.released.count == 2)
    #expect(result.released.allSatisfy { front(desk, for: $0) == .eligible })
    #expect(desk.updates.isEmpty)
    #expect(desk.ledger.snapshot.dropped == 0)
    #expect(desk.isOpen())
}

@Test(arguments: [
    "Docs🔊", "Docs 🔴", "Docs 🔊 2", "Docs 🔊 🔊", "Docs - Bank", "Doc 🔊", "Bank 🔊", " 🔊", "",
])
func anyOtherTitleChangeIsStillUnchecked(title: String) async {
    let desk = await desk()
    desk.arrives()
    desk.world.goes(2, to: .allowed, title: title)
    #expect(!desk.isOpen())
    #expect(desk.arrives())
    let released = await desk.survey().released
    #expect(released.allSatisfy { front(desk, for: $0) != .eligible })
}

@Test func aBrowserThatAddsNoSoundMarkGetsNoException() async {
    let desk = await desk(browser: "org.mozilla.firefox")
    desk.world.goes(2, to: .allowed, title: "Docs 🔊")
    #expect(!desk.isOpen())
    #expect(desk.arrives())
}

@Test func withTheSwitchOffASoundMarkIsRefusedAsBefore() async {
    let desk = await desk(isOn: false)
    desk.world.goes(2, to: .allowed, title: "Docs 🔊")
    #expect(!desk.isOpen())
    #expect(desk.arrives())
}

@Test func theNextCheckStillNamesAWindowThatPlaysSound() {
    let records = WindowRecords()
    let place = CGRect(x: 0, y: 0, width: 800, height: 600)
    func plan(_ listed: String, _ accessibility: String) -> CaptureFilterPlan {
        let window = ScreenWindow(windowID: 2, processID: 20, title: listed, frame: place)
            .marked(by: chrome)
        let reads = records.browserReads(
            windows: [window],
            browserPIDs: [20],
            inTime: { true },
            candidates: { _ in [TitledWindow(frame: place, title: accessibility)] }
        )
        return CaptureFilterPlan.make(
            apps: [ScreenApp(processID: 20, bundleID: chrome, kind: .browser)],
            windows: [window],
            exclusions: WindowWorld.exclusions,
            ownProcessID: WindowWorld.ownProcessID,
            browserReads: reads,
            checkedBrowserWindows: true
        )
    }
    let quiet = plan("Docs", "Docs - Google Chrome")
    let playing = plan("Docs 🔊", "Docs - Audio playing - Google Chrome")
    let other = plan("Docs 🔴", "Docs - Google Chrome")
    #expect(quiet.shownWindows == [2: 20])
    #expect(playing.shownWindows == [2: 20])
    #expect(playing.streamChange(from: quiet) == .none)
    #expect(other.shownWindows == [:])
}
