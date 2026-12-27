import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var walks = 0
    private var apps: [Int32] = []

    var callCount: Int { lock.withLock { calls } }
    var walkCount: Int { lock.withLock { walks } }
    var appsRead: [Int32] { lock.withLock { apps } }

    func listed(_ app: Int32, cost: Int) {
        lock.withLock {
            calls += cost
            apps.append(app)
        }
    }

    func walked() {
        lock.withLock { walks += 1 }
    }

    func reset() {
        lock.withLock {
            calls = 0
            walks = 0
            apps = []
        }
    }
}

private struct CountedWindow: WindowAddressSource {
    var frame: CGRect?
    var title: String?
    var url: String?
    let tally: Tally

    func address() -> String? {
        tally.walked()
        return url
    }
}

private struct Desk {
    var windows: [ScreenWindow] = []
    var titled: [Int32: [WindowTitle]] = [:]
    var browser: [Int32: [CountedWindow]] = [:]
    let tally = Tally()

    init() {
        var id: UInt32 = 1
        for app in Int32(1)...10 {
            for index in 0..<(app <= 2 ? 4 : 3) {
                let frame = Self.frame(app, index)
                windows.append(
                    ScreenWindow(windowID: id, processID: app, title: "W\(id)", frame: frame)
                )
                titled[app, default: []].append(WindowTitle(frame: frame, title: "W\(id)"))
                id += 1
            }
        }
        for app in Int32(11)...12 {
            for index in 0..<4 {
                let frame = Self.frame(app, index)
                windows.append(
                    ScreenWindow(
                        windowID: id,
                        processID: app,
                        title: "B\(id)",
                        frame: frame,
                        isOnScreen: index < 3
                    )
                )
                browser[app, default: []].append(
                    CountedWindow(
                        frame: frame,
                        title: "B\(id)",
                        url: "https://page.example.com/\(id)",
                        tally: tally
                    )
                )
                id += 1
            }
        }
    }

    static func frame(_ app: Int32, _ index: Int) -> CGRect {
        CGRect(x: Int(app) * 10 + index, y: index * 5, width: 600, height: 400)
    }

    func survey(_ records: WindowRecords, inTime: () -> Bool = { true }) -> (
        WindowTitleReads, BrowserWindowReads
    ) {
        let titles = records.titleReads(
            windows: windows,
            processIDs: Set(1...10),
            inTime: inTime,
            candidates: { app in
                let found = titled[app]
                tally.listed(app, cost: 1 + 3 * (found?.count ?? 0))
                return found
            }
        )
        let pages = records.browserReads(
            windows: windows,
            browserPIDs: [11, 12],
            inTime: inTime,
            candidates: { app in
                let found = browser[app] ?? []
                tally.listed(app, cost: 2 + 4 * found.count)
                return found
            }
        )
        return (titles, pages)
    }

    func plan(_ records: WindowRecords, inTime: () -> Bool = { true }) -> CaptureFilterPlan {
        let (titles, pages) = survey(records, inTime: inTime)
        let apps =
            (1...10).map {
                ScreenApp(processID: $0, bundleID: "com.example.app\($0)", kind: .embedsChromium)
            }
            + (11...12).map {
                ScreenApp(processID: $0, bundleID: "com.example.browser\($0)", kind: .browser)
            }
        return CaptureFilterPlan.make(
            apps: apps,
            windows: windows,
            exclusions: .defaults,
            ownProcessID: 99,
            browserReads: pages,
            titleReads: titles
        )
    }
}

@Test func aDeskWithNothingChangingCostsAFewAccessibilityCallsPerSurveyAfterTheFirst() {
    let desk = Desk()
    let records = WindowRecords()
    _ = desk.survey(records)
    #expect(desk.tally.callCount <= 142)
    #expect(desk.tally.walkCount == 6)
    var calls: [Int] = []
    var walks: [Int] = []
    for _ in 0..<16 {
        desk.tally.reset()
        _ = desk.survey(records)
        calls.append(desk.tally.callCount)
        walks.append(desk.tally.walkCount)
    }
    #expect(calls.allSatisfy { $0 <= 31 })
    #expect(calls.reduce(0, +) <= 460)
    #expect(walks.allSatisfy { $0 == WindowRecords.refreshesPerSurvey })
    #expect(records.count == 38)
}

@Test func aRebuiltPlanWithTheSameWindowsAndRecordsLeavesTheStreamAndGateAlone() async {
    let desk = Desk()
    let records = WindowRecords()
    let first = desk.plan(records)
    #expect(first.exceptedWindowIDs == [36, 40])
    let second = desk.plan(records, inTime: { false })
    #expect(second == first)
    var sync = FilterSync()
    sync.started(on: [1], plan: first)
    let gate = CaptureGate(exclusions: .defaults, listWindows: { [] })
    gate.filterApplied(first, exclusions: .defaults)
    let applied = Tally()
    let outcome = await sync.sync(
        to: second,
        displays: [1],
        now: ContinuousClock.now,
        gate: gate,
        exclusions: .defaults
    ) { _ in
        applied.walked()
        return true
    }
    #expect(outcome == .unchanged)
    #expect(applied.walkCount == 0)
    #expect(gate.verdict(onDisplayAt: .zero) == .allowed(FilterInEffect(first)))
}

@Test func aChangedTitleMakesTheRecordUnreadUntilTheWindowIsReadAgain() {
    let records = WindowRecords()
    let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
    let before = ScreenWindow(windowID: 5, processID: 3, title: "Draft", frame: frame)
    let first = records.titleReads(
        windows: [before],
        processIDs: [3],
        inTime: { true },
        candidates: { _ in [WindowTitle(frame: frame, title: "Draft")] }
    )
    #expect(first.titles == [5: ["Draft"]])
    var after = before
    after.title = "Ledger"
    let failed = records.titleReads(
        windows: [after],
        processIDs: [3],
        inTime: { true },
        candidates: { _ in nil }
    )
    #expect(failed.unread == [5])
    #expect(failed.titles.isEmpty)
    let reread = records.titleReads(
        windows: [after],
        processIDs: [3],
        inTime: { true },
        candidates: { _ in [WindowTitle(frame: frame, title: "Ledger")] }
    )
    #expect(reread.titles == [5: ["Ledger"]])
}

@Test func aSlowAppGoesToTheBackSoTheOtherAppsAreReadNextSurvey() {
    let records = WindowRecords()
    let windows = (1...3).map { app in
        ScreenWindow(
            windowID: UInt32(app),
            processID: Int32(app),
            title: "W\(app)",
            frame: Desk.frame(Int32(app), 0)
        )
    }
    let tally = Tally()
    var spent = 0
    func survey() -> WindowTitleReads {
        spent = 0
        return records.titleReads(
            windows: windows,
            processIDs: [1, 2, 3],
            inTime: { spent < 10 },
            candidates: { app in
                tally.listed(app, cost: 1)
                spent += app == 1 ? 10 : 1
                return [WindowTitle(frame: Desk.frame(app, 0), title: "W\(app)")]
            }
        )
    }
    let first = survey()
    #expect(first.titles.keys.sorted() == [1])
    let second = survey()
    #expect(second.titles.keys.sorted() == [1, 2, 3])
    #expect(tally.appsRead == [1, 2, 3, 1])
}

@Test func theOldestRecordsAreRefreshedInTurnAcrossApps() {
    let desk = Desk()
    let records = WindowRecords()
    _ = desk.survey(records)
    var read: [Int32] = []
    for _ in 0..<12 {
        desk.tally.reset()
        _ = desk.survey(records)
        read += desk.tally.appsRead.filter { $0 <= 10 }
    }
    #expect(Set(read) == Set(1...10))
}

@Test func recordsGoWhenTheirWindowLeavesTheList() {
    let desk = Desk()
    let records = WindowRecords()
    _ = desk.survey(records)
    #expect(records.record(of: 1) != nil)
    var smaller = desk
    smaller.windows.removeAll { $0.windowID == 1 }
    _ = smaller.survey(records)
    #expect(records.record(of: 1) == nil)
    smaller.windows.append(desk.windows[0])
    let (titles, _) = smaller.survey(records, inTime: { false })
    #expect(titles.unread.contains(1))
}

@Test func aReadThatFindsNothingDropsTheRecordButAnAppThatCannotBeListedKeepsIt() {
    let records = WindowRecords()
    let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
    let window = ScreenWindow(windowID: 5, processID: 3, title: "Draft", frame: frame)
    func read(_ found: [WindowTitle]?) -> WindowTitleReads {
        records.titleReads(
            windows: [window],
            processIDs: [3],
            inTime: { true },
            candidates: { _ in found }
        )
    }
    _ = read([WindowTitle(frame: frame, title: "Draft")])
    #expect(read(nil).titles == [5: ["Draft"]])
    #expect(read([]).unread == [5])
    #expect(records.record(of: 5) == nil)
}

@Test func onlyBrowserWindowsThatAreDueAreWalked() {
    let desk = Desk()
    let records = WindowRecords()
    _ = desk.survey(records)
    var changed = desk
    let index = changed.windows.firstIndex { $0.windowID == 34 } ?? 0
    changed.windows[index].title = "B34 next"
    changed.browser[11]?[1].title = "B34 next"
    for _ in 0..<3 {
        _ = changed.survey(records)
    }
    desk.tally.reset()
    let (_, pages) = changed.survey(records, inTime: { false })
    #expect(desk.tally.walkCount == 0)
    #expect(pages.addresses[34] == "https://page.example.com/34")
    #expect(pages.unreadable.contains(36))
    #expect(records.record(of: 34)?.windowTitle == "B34 next")
}
