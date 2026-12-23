import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private final class WindowList: @unchecked Sendable {
    private let lock = NSLock()
    private var windows: [OnScreenWindow] = []

    func set(_ windows: [OnScreenWindow]) { lock.withLock { self.windows = windows } }
    func get() -> [OnScreenWindow] { lock.withLock { windows } }
}

private let display = CGRect(x: 0, y: 0, width: 1_000, height: 800)
private let otherDisplay = CGRect(x: 1_000, y: 0, width: 1_000, height: 800)
private let place = CGRect(x: 100, y: 100, width: 400, height: 300)

private func chromeWindow(_ id: UInt32, _ title: String, at frame: CGRect = place)
    -> OnScreenWindow
{
    OnScreenWindow(windowID: id, processID: 12, title: title, frame: frame)
}

private func plan() -> CaptureFilterPlan {
    var plan = CaptureFilterPlan(includedProcessIDs: [10, 12], exceptedWindowIDs: [300])
    plan.browserProcessIDs = [12]
    plan.clearedBrowserWindows = [200: "Docs"]
    return plan
}

private func gate(_ list: WindowList) -> CaptureGate {
    let gate = CaptureGate(exclusions: .defaults, listWindows: { list.get() })
    gate.filterApplied(plan(), exclusions: .defaults)
    return gate
}

@Test func framesPassWhileEveryBrowserWindowIsAsChecked() {
    let list = WindowList()
    list.set([
        chromeWindow(200, "Docs"),
        chromeWindow(300, "Bank"),
        OnScreenWindow(windowID: 400, processID: 10, title: "Groceries", frame: place),
    ])
    #expect(gate(list).allowsFrame(onDisplayAt: display))
}

@Test func aBrowserWindowWithANewTitleHoldsFramesBack() {
    let list = WindowList()
    list.set([chromeWindow(200, "Chase - Sign in")])
    #expect(!gate(list).allowsFrame(onDisplayAt: display))
}

@Test func aNewBrowserWindowHoldsFramesBack() {
    let list = WindowList()
    list.set([chromeWindow(200, "Docs"), chromeWindow(201, "New Tab")])
    #expect(!gate(list).allowsFrame(onDisplayAt: display))
}

@Test func aNewPrivateWindowInAnyAppHoldsFramesBack() {
    let list = WindowList()
    list.set([
        OnScreenWindow(windowID: 401, processID: 10, title: "Private Browsing", frame: place)
    ])
    #expect(!gate(list).allowsFrame(onDisplayAt: display))
}

@Test func aWindowOfAnOrdinaryAppHoldsFramesBackUntilThePlanHasReadItsTitle() {
    let list = WindowList()
    var checked = plan()
    checked.titleCheckedProcessIDs = [10]
    checked.clearedWindows = [400: "Groceries"]
    let gate = CaptureGate(exclusions: .defaults, listWindows: { list.get() })
    gate.filterApplied(checked, exclusions: .defaults)
    let menu = OnScreenWindow(
        windowID: 402,
        processID: 10,
        title: "",
        frame: CGRect(x: 0, y: 0, width: 50, height: 50),
        layer: 101
    )
    list.set([OnScreenWindow(windowID: 400, processID: 10, title: "Groceries", frame: place), menu])
    #expect(gate.allowsFrame(onDisplayAt: display))
    list.set([OnScreenWindow(windowID: 400, processID: 10, title: "Payroll", frame: place)])
    #expect(!gate.allowsFrame(onDisplayAt: display))
    list.set([OnScreenWindow(windowID: 401, processID: 10, title: "Groceries", frame: place)])
    #expect(!gate.allowsFrame(onDisplayAt: display))
}

private func allows(_ title: String, checked: String, in window: UInt32 = 400) -> Bool {
    let list = WindowList()
    var plan = plan()
    plan.titleCheckedProcessIDs = [10]
    plan.clearedWindows = [400: checked]
    let gate = CaptureGate(exclusions: .defaults, listWindows: { list.get() })
    gate.filterApplied(plan, exclusions: .defaults)
    list.set([OnScreenWindow(windowID: window, processID: 10, title: title, frame: place)])
    return gate.allowsFrame(onDisplayAt: display)
}

@Test func aSpinnerOrACountInAnOrdinaryAppsTitleDoesNotHoldFramesBack() {
    #expect(allows("⠙ codex", checked: "⠋ codex"))
    #expect(allows("codex", checked: "⠋ codex"))
    #expect(allows("Timer 0:59", checked: "Timer 1:00"))
    #expect(!allows("⠙ payroll", checked: "⠋ codex"))
    #expect(!allows("⠙ codex", checked: "⠋ codex", in: 401))
    #expect(!allows("⠙", checked: ""))
}

@Test func aPrivateWordStillHoldsFramesBackBesideASpinner() {
    #expect(!allows("⠙ Private Browsing", checked: "⠋ codex"))
    #expect(!allows("⠙ Private Browsing", checked: "⠋ Private Browsing"))
}

@Test func aCountInABrowsersTitleStillHoldsFramesBack() {
    let list = WindowList()
    list.set([chromeWindow(200, "Docs 2")])
    var cleared = plan()
    cleared.clearedBrowserWindows = [200: "Docs 1"]
    let gate = gate(list)
    gate.filterApplied(cleared, exclusions: .defaults)
    #expect(!gate.allowsFrame(onDisplayAt: display))
    cleared.clearedBrowserWindows = [:]
    cleared.localOnlyBrowserWindows = [200: "Docs 1"]
    gate.filterApplied(cleared, exclusions: .defaults)
    #expect(!gate.allowsFrame(onDisplayAt: display))
}

@Test func windowsOnAnotherDisplayDoNotMatter() {
    let list = WindowList()
    list.set([chromeWindow(201, "New Tab", at: place.offsetBy(dx: 1_000, dy: 0))])
    let gate = gate(list)
    #expect(gate.allowsFrame(onDisplayAt: display))
    #expect(!gate.allowsFrame(onDisplayAt: otherDisplay))
}

@Test func framesWaitWhileANewFilterIsApplied() {
    let list = WindowList()
    let gate = gate(list)
    gate.filterChanging()
    #expect(!gate.allowsFrame(onDisplayAt: display))
    gate.filterApplied(plan(), exclusions: .defaults)
    #expect(gate.allowsFrame(onDisplayAt: display))
    gate.reset()
    #expect(!gate.allowsFrame(onDisplayAt: display))
}
