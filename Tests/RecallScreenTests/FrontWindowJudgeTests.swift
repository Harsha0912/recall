import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

private let chrome = FrontApp(
    processID: 40,
    bundleID: "com.google.Chrome",
    name: "Google Chrome",
    isBrowser: true
)
private let notes = FrontApp(
    processID: 50,
    bundleID: "com.apple.UserNotificationCenter",
    name: "UserNotificationCenter",
    isBrowser: false
)
private let editor = FrontApp(
    processID: 60,
    bundleID: "com.example.editor",
    name: "Editor",
    isBrowser: false
)
private let ownProcess: Int32 = 99

private let dialog = OnScreenWindow(
    windowID: 501,
    processID: 50,
    title: "",
    frame: CGRect(x: 400, y: 300, width: 420, height: 180)
)
private let privateChrome = OnScreenWindow(
    windowID: 401,
    processID: 40,
    title: "",
    frame: CGRect(x: 0, y: 0, width: 1_200, height: 800)
)
private let editorWindow = OnScreenWindow(
    windowID: 601,
    processID: 60,
    title: "notes.txt",
    frame: CGRect(x: 100, y: 100, width: 900, height: 600)
)

private func apps(_ processID: Int32) -> FrontApp? {
    [chrome, notes, editor].first { $0.processID == processID }
}

private func reads(_ app: FrontApp, _ window: OnScreenWindow) -> FrontWindowRead? {
    switch window.windowID {
    case privateChrome.windowID: FrontWindowRead(title: "New Incognito Tab", page: nil)
    case editorWindow.windowID: FrontWindowRead(title: "notes.txt", page: nil)
    default: FrontWindowRead(title: "", page: nil)
    }
}

private func judge(_ windows: [OnScreenWindow], filter: FilterInEffect?) -> FrontWindowBlock? {
    FrontWindowJudge.block(
        windows: windows,
        ownProcessID: ownProcess,
        filter: filter,
        exclusions: .defaults,
        app: apps,
        read: reads
    )
}

private let leavingOutPrivateChrome = FilterInEffect(
    includedProcessIDs: [40, 50, 60],
    exceptedWindowIDs: [privateChrome.windowID]
)

@Test func aPrivateBrowserWindowBehindASystemDialogDoesNotStopFrames() {
    #expect(judge([dialog, privateChrome, editorWindow], filter: leavingOutPrivateChrome) == nil)
}

@Test func aPrivateBrowserWindowBehindAnotherAppDoesNotStopFrames() {
    #expect(judge([editorWindow, privateChrome], filter: leavingOutPrivateChrome) == nil)
    #expect(judge([editorWindow, privateChrome], filter: nil) == nil)
}

@Test func aPrivateWindowInFrontThatTheFilterAlreadyLeavesOutDoesNotStopFrames() {
    #expect(judge([privateChrome, editorWindow], filter: leavingOutPrivateChrome) == nil)
}

@Test func aPrivateWindowInFrontThatTheFilterHasNotCaughtStopsFrames() {
    let block = judge(
        [privateChrome, editorWindow],
        filter: FilterInEffect(includedProcessIDs: [40, 60], exceptedWindowIDs: [])
    )
    #expect(block == FrontWindowBlock(reason: .privateWindow, app: "Google Chrome"))
}

@Test func aSystemDialogAtAHigherLayerIsLookedPastToTheFrontNormalWindow() {
    var raised = dialog
    raised.layer = 8
    let block = judge(
        [raised, privateChrome],
        filter: FilterInEffect(includedProcessIDs: [40, 50], exceptedWindowIDs: [])
    )
    #expect(block?.app == "Google Chrome")
    #expect(judge([raised, editorWindow], filter: nil) == nil)
}

private func judge(_ windows: [OnScreenWindow], arrived: FrontWindowStamp) -> FrontWindowBlock? {
    FrontWindowJudge.block(
        windows: windows,
        ownProcessID: ownProcess,
        filter: nil,
        exclusions: .defaults,
        app: apps,
        read: reads,
        arrived: arrived
    )
}

@Test func aFrameIsDroppedWhenTheFrontWindowChangedWhileItWasHeld() {
    let sameWindow = FrontWindowStamp(windowID: editorWindow.windowID, title: "notes.txt")
    let otherWindow = FrontWindowStamp(windowID: 777, title: "notes.txt")
    let renamed = FrontWindowStamp(windowID: editorWindow.windowID, title: "bank.txt")

    #expect(judge([editorWindow], arrived: sameWindow) == nil)
    #expect(judge([editorWindow], arrived: otherWindow)?.reason == .frontWindowChanged)
    #expect(judge([editorWindow], arrived: renamed)?.reason == .frontWindowChanged)
}

@Test func aFrameIsDroppedWhenTheFrontWindowCameOrWentWhileItWasHeld() {
    let editor = FrontWindowStamp(editorWindow)
    let noWindow = FrontWindowStamp(nil)

    #expect(judge([], arrived: editor)?.reason == .frontWindowChanged)
    #expect(judge([editorWindow], arrived: noWindow)?.reason == .frontWindowChanged)
    #expect(judge([], arrived: noWindow) == nil)
}

@Test func aFrontWindowFromAnAppWithNoBundleIDStopsFrames() {
    let stranger = OnScreenWindow(
        windowID: 701,
        processID: 70,
        title: "Bank login",
        frame: CGRect(x: 0, y: 0, width: 900, height: 600)
    )
    #expect(
        judge([stranger, editorWindow], filter: nil)
            == FrontWindowBlock(reason: .unidentifiedApp, app: nil)
    )
    let leavingOutStranger = FilterInEffect(includedProcessIDs: [60], exceptedWindowIDs: [])
    #expect(judge([stranger, editorWindow], filter: leavingOutStranger) == nil)
}
