import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private struct TitledWindow: WindowAddressSource {
    let frame: CGRect?
    let title: String?
    var page = "https://allowed.test"

    func address() -> String? { page }
}

private let chrome = "com.google.Chrome"

private func desk(isOn: Bool = true) async -> NamedDesk {
    let world = WindowWorld(browser: chrome)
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
func aSoundMarkThatChangesIsCheckedAtOnceWithoutAFilterChange(
    before: String,
    after: String
) async throws {
    let desk = await desk()
    desk.world.goes(2, to: .allowed, title: before)
    await desk.survey()
    desk.arrives()
    let screen = try #require(WindowWorld.screens[1])
    let ticket = try #require(desk.flow.fillTicket(onDisplay: 1, at: screen))

    desk.world.goes(2, to: .allowed, title: after)
    #expect(!desk.isOpen())
    #expect(desk.arrives())
    var asked = squareFrame(x: 10, at: 1)
    asked.origin = .snapshot
    asked.fillTicket = ticket
    asked.heldAt = desk.world.time
    #expect(desk.flow.arrived(asked, onDisplayAt: screen))
    #expect(desk.ledger.snapshot.drops == [.unjudgedWindow: 2])

    let result = await desk.survey()
    #expect(!result.filterChanged)
    #expect(result.released.count == 1)
    #expect(result.released.allSatisfy { front(desk, for: $0) != .eligible })
    #expect(desk.updates.isEmpty)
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

private final class Browser: @unchecked Sendable {
    static let screen = CGRect(x: 0, y: 0, width: 4_000, height: 700)
    let start = ContinuousClock.now
    private let records = WindowRecords()
    private let lock = NSLock()
    private var title = "Docs"
    private var page = "https://allowed.test"
    private var passed: Duration = .zero
    private let count: Int

    init(windows count: Int) { self.count = count }

    var now: ContinuousClock.Instant { lock.withLock { start + passed } }

    func goes(to page: String, title: String) {
        lock.withLock { (self.page, self.title) = (page, title) }
    }

    func pass(_ time: Duration) { lock.withLock { passed += time } }

    private var windows: [ScreenWindow] {
        let title = lock.withLock { title }
        return (1...count).map { number in
            ScreenWindow(
                windowID: UInt32(number),
                processID: 20,
                title: number == count ? title : "Page \(number)",
                frame: CGRect(x: 500 * (number - 1), y: 0, width: 400, height: 300)
            )
            .marked(by: chrome)
        }
    }

    var listed: [OnScreenWindow] {
        windows.map {
            OnScreenWindow(
                windowID: $0.windowID,
                processID: 20,
                title: $0.title,
                frame: $0.frame
            )
        }
    }

    var owners: [UInt32: Int32] {
        Dictionary(uniqueKeysWithValues: windows.map { ($0.windowID, $0.processID) })
    }

    func plan() -> CaptureFilterPlan {
        let page = lock.withLock { page }
        let windows = windows
        let reads = records.browserReads(
            windows: windows,
            browserPIDs: [20],
            inTime: { true },
            candidates: { _ in
                windows.map { window in
                    let plain = window.titleWithoutSoundMark ?? window.title
                    return TitledWindow(
                        frame: window.frame,
                        title: plain + " - Google Chrome",
                        page: window.windowID == UInt32(self.count) ? page : "https://allowed.test"
                    )
                }
            }
        )
        return CaptureFilterPlan.make(
            apps: [ScreenApp(processID: 20, bundleID: chrome, kind: .browser)],
            windows: windows,
            exclusions: WindowWorld.exclusions,
            ownProcessID: WindowWorld.ownProcessID,
            browserReads: reads,
            checkedBrowserWindows: true
        )
    }
}

@Test(arguments: [1, 6])
func aPictureTakenBehindASoundMarkIsNeverSaved(windows: Int) async throws {
    let browser = Browser(windows: windows)
    let ledger = FrameLedger()
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: WindowWorld.exclusions,
        ledger: ledger,
        listWindows: { browser.listed },
        now: { browser.now }
    )
    let first = browser.plan()
    #expect(first.shownWindowIDs.count == windows)
    await flow.started(plan: first, displays: [1])
    let ticket = try #require(flow.fillTicket(onDisplay: 1, at: Browser.screen))

    browser.goes(to: "https://excluded.test", title: "Docs 🔊")
    var picture = squareFrame(x: 10, at: 1)
    picture.heldAt = browser.now
    #expect(flow.arrived(picture, onDisplayAt: Browser.screen))
    picture.origin = .snapshot
    picture.fillTicket = ticket
    #expect(flow.arrived(picture, onDisplayAt: Browser.screen))
    #expect(flow.fillTicket(onDisplay: 1, at: Browser.screen) == nil)

    browser.goes(to: "https://excluded.test", title: "Docs")
    browser.pass(.seconds(1))
    let result = await flow.surveyed(
        startedAt: browser.now,
        plan: browser.plan(),
        displays: [1],
        listed: browser.owners
    ) { _ in true }
    #expect(result.released.isEmpty)
    #expect(ledger.snapshot.held == 0)
    #expect(ledger.snapshot.drops[.unjudgedWindow] == 2)
}
