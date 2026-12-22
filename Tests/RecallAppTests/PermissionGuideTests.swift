import AppKit
import RecallKit
import Testing

@testable import RecallApp

private let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
private let app = URL(fileURLWithPath: "/Applications/Recall.app")

private func height(_ width: CGFloat) -> CGFloat { width > 300 ? 150 : 260 }

private func window(
    _ owner: String,
    _ process: pid_t,
    _ frame: CGRect,
    layer: Int = 0
) -> PermissionGuideDesktop.Window {
    PermissionGuideDesktop.Window(owner: owner, process: process, layer: layer, frame: frame)
}

@MainActor
private func guideModel(
    _ permission: Permission = .accessibility,
    bundle: URL = app,
    isTemporary: Bool = false
) -> PermissionGuideModel {
    PermissionGuideModel(
        permission: permission,
        bundle: bundle,
        name: "Recall",
        isTemporary: isTemporary
    )
}

@MainActor
private final class Desk {
    var desktop = PermissionGuideDesktop(settings: CGRect(x: 400, y: 260, width: 715, height: 620))
    var granted = false
    var time: TimeInterval = 100
    var opened: [URL] = []
    var reads = 0
    let guide = PermissionGuide()

    init(isTemporary: Bool = false) {
        guide.schedules = false
        guide.bundle = app
        guide.isTemporary = { _ in isTemporary }
        guide.openSettings = { [unowned self] in opened.append($0) }
        guide.isGranted = { [unowned self] _ in granted }
        guide.desktop = { [unowned self] in
            reads += 1
            return desktop
        }
        guide.screens = { [screen] }
        guide.now = { [unowned self] in time }
    }

    func pass(_ seconds: TimeInterval) {
        time += seconds
        guide.update()
    }
}

@Test func thePanelSitsRightUnderTheSettingsWindow() {
    let settings = CGRect(x: 400, y: 260, width: 715, height: 620)
    let placement = PermissionGuidePlacement.fit(settings: settings, screen: screen, height: height)
    #expect(placement.side == .below)
    #expect(placement.frame.maxY == settings.minY - PermissionGuidePlacement.gap)
    #expect(placement.frame.midX > settings.midX)
    #expect(placement.frame.maxX <= settings.maxX)
}

@Test func thePanelMovesBesideTheSettingsWindowWhenThereIsNoRoomUnderIt() {
    let settings = CGRect(x: 400, y: 20, width: 715, height: 900)
    let right = PermissionGuidePlacement.fit(settings: settings, screen: screen, height: height)
    #expect(right.side == .right)
    #expect(!right.frame.intersects(settings))
    let moved = settings.offsetBy(dx: 390, dy: 0)
    let left = PermissionGuidePlacement.fit(settings: moved, screen: screen, height: height)
    #expect(left.side == .left)
    #expect(!left.frame.intersects(moved))
}

@Test func onAFullScreenThePanelCoversOnlyTheSidebar() {
    let placement = PermissionGuidePlacement.fit(settings: screen, screen: screen, height: height)
    #expect(placement.side == .overSidebar)
    #expect(placement.frame.maxX <= screen.minX + PermissionGuidePlacement.sidebarWidth)
    #expect(screen.minY <= placement.frame.minY)
}

@Test(arguments: [
    CGRect(x: -1200, y: 300, width: 715, height: 500), CGRect(x: 10, y: 5, width: 715, height: 590),
    CGRect(x: 700, y: -40, width: 715, height: 620), CGRect(x: 0, y: 500, width: 715, height: 440),
])
func thePanelNeverCoversTheListsOnAnyDisplay(settings: CGRect) {
    for display in [screen, CGRect(x: -1280, y: 0, width: 1280, height: 720)]
    where display.intersects(settings) {
        let placement = PermissionGuidePlacement.fit(
            settings: settings,
            screen: display,
            height: height
        )
        let lists = CGRect(
            x: settings.minX + PermissionGuidePlacement.sidebarWidth + 1,
            y: settings.minY,
            width: settings.width - PermissionGuidePlacement.sidebarWidth - 1,
            height: settings.height
        )
        #expect(!placement.frame.intersects(lists))
        #expect(placement.frame.minX >= display.minX && placement.frame.maxX <= display.maxX)
    }
}

@Test func theSettingsWindowIsToldApartFromItsSheetsAndQuestions() {
    let main = CGRect(x: 400, y: 260, width: 715, height: 620)
    let sheet = CGRect(x: 500, y: 300, width: 400, height: 200)
    let question = CGRect(x: 600, y: 100, width: 420, height: 180)
    let desktop = PermissionGuideDesktop.read(
        windows: [
            window("Safari", 9, screen),
            window("System Settings", 5, sheet),
            window("System Settings", 5, main),
            window("universalAccessAuthWarn", 7, question, layer: 8),
        ],
        settingsProcess: 5,
        frontmost: 5,
        own: 1
    )
    #expect(desktop.settings == main)
    #expect(desktop.questions == [sheet, question])
    #expect(desktop.isInFront)
}

@Test func thePanelIsOnlyForWhenSettingsOrRecallIsInFront() {
    func isInFront(_ process: pid_t) -> Bool {
        PermissionGuideDesktop.read(
            windows: [],
            settingsProcess: 5,
            frontmost: process,
            own: 1
        ).isInFront
    }
    #expect(isInFront(5) && isInFront(1) && !isInFront(9))
}

@MainActor
@Test func openingAListShowsThePanelAndAsksNothing() {
    let desk = Desk()
    desk.guide.open(.accessibility)
    #expect(desk.opened == [Permission.accessibility.settingsURL])
    desk.pass(0.1)
    #expect(desk.guide.isOpen)
    #expect(desk.guide.placement?.side == .below)
    #expect(desk.guide.panel?.frame == desk.guide.placement?.frame)
}

@MainActor
@Test func theMicrophoneAndAccessThatIsAlreadyOnGetNoPanel() {
    let desk = Desk()
    desk.guide.open(.microphone)
    #expect(!desk.guide.isOpen)
    desk.granted = true
    desk.guide.open(.screenRecording)
    #expect(!desk.guide.isOpen)
    #expect(desk.opened.count == 2)
}

@MainActor
@Test func thePanelFollowsTheSettingsWindowAndThenLeavesNothingRunning() {
    let desk = Desk()
    desk.guide.open(.screenRecording)
    desk.pass(0.1)
    let first = desk.guide.placement
    desk.desktop.settings = desk.desktop.settings?.offsetBy(dx: 60, dy: 20)
    desk.pass(0.1)
    #expect(desk.guide.placement?.frame == first?.frame.offsetBy(dx: 60, dy: 20))
    desk.guide.close()
    let reads = desk.reads
    desk.pass(5)
    #expect(desk.reads == reads)
    #expect(desk.guide.panel == nil)
}

@MainActor
@Test func thePanelGoesAwayOnceAccessIsOnAndNeverSaysSoItself() {
    let desk = Desk()
    desk.guide.open(.accessibility)
    desk.pass(0.1)
    desk.guide.model?.dragBegan()
    desk.guide.dragEnded(accepted: true, at: .zero)
    #expect(desk.guide.model?.stage == .dropped)
    #expect(desk.guide.model?.title == "Check that Recall’s switch is on")
    desk.granted = true
    desk.pass(1)
    #expect(!desk.guide.isOpen)
}

@MainActor
@Test func thePanelClosesWithSystemSettingsButWaitsForItToOpen() {
    let desk = Desk()
    let shown = desk.desktop
    desk.desktop = PermissionGuideDesktop(
        settings: nil,
        isSettingsRunning: false,
        isInFront: false
    )
    desk.guide.open(.accessibility)
    desk.pass(5)
    #expect(desk.guide.isOpen)
    desk.desktop = shown
    desk.pass(1)
    #expect(desk.guide.placement != nil)
    desk.desktop = PermissionGuideDesktop(
        settings: nil,
        isSettingsRunning: false,
        isInFront: false
    )
    desk.pass(1)
    #expect(!desk.guide.isOpen)
}

@MainActor
@Test func aSettingsWindowThatIsAwayTooLongEndsThePanel() {
    let desk = Desk()
    desk.guide.open(.accessibility)
    desk.pass(0.1)
    desk.desktop.settings = nil
    desk.pass(60)
    #expect(desk.guide.isOpen)
    desk.pass(PermissionGuide.patience)
    #expect(!desk.guide.isOpen)
}

@MainActor
@Test func aDragThatTheListRefusesShowsTheExactClicks() {
    let desk = Desk()
    desk.guide.open(.accessibility)
    desk.pass(0.1)
    desk.guide.model?.dragBegan()
    desk.guide.dragEnded(accepted: false, at: NSPoint(x: 800, y: 600))
    #expect(desk.guide.model?.stage == .steps)
    desk.guide.model?.showDrag()
    desk.guide.model?.dragBegan()
    desk.guide.dragEnded(accepted: false, at: NSPoint(x: 1500, y: 5))
    #expect(desk.guide.model?.stage == .drag)
}

@MainActor
@Test func aTemporaryCopyIsNeverOfferedForDragging() {
    let desk = Desk(isTemporary: true)
    desk.guide.open(.accessibility)
    let model = desk.guide.model
    #expect(model?.showsTile == false)
    model?.dragBegan()
    model?.showSteps()
    model?.showDrag()
    #expect(model?.stage == .moveFirst)
    #expect(model?.title == "Move Recall to Applications first")
    let moved = "/private/var/folders/a/b/T/AppTranslocation/C/d/Recall.app"
    #expect(PermissionGuideModel.isTemporary(URL(fileURLWithPath: moved)) { _ in false })
    #expect(PermissionGuideModel.isTemporary(app) { _ in true })
    #expect(!PermissionGuideModel.isTemporary(app) { _ in false })
}

@MainActor
@Test func theStepsNameTheCopyThatIsRunning() {
    #expect(guideModel().steps[1] == "Open Applications, choose Recall and click Open.")
    let other = URL(fileURLWithPath: "/Volumes/Work/Apps/Recall.app")
    #expect(guideModel(bundle: other).steps[1].contains("/Volumes/Work/Apps"))
    #expect(guideModel(.screenRecording).steps[0].contains("first list"))
}

@MainActor
@Test func aSwitchThatIsOnButDoesNotWorkIsRemovedAndAddedAgain() {
    let model = guideModel()
    #expect(!model.detail.contains("click −"))
    model.dragBegan()
    model.dragEnded(accepted: true, overSettings: true)
    #expect(model.detail.contains("select Recall in the list, click −, then add it again"))
    model.showSteps()
    #expect(model.detail.contains("select Recall in the list, click −, then add it again"))
}

@MainActor
@Test func theWordsPointAtTheList() {
    let model = guideModel()
    let titles = [PermissionGuidePlacement.Side.below, .above, .right, .left, .overSidebar].map {
        model.side = $0
        return model.title
    }
    #expect(
        titles.map { $0.replacingOccurrences(of: "Drag Recall into the list ", with: "") }
            == ["above", "below", "on the left", "on the right", "on the right"]
    )
}

@MainActor
@Test func theTileHandsOverTheRunningCopyAsAFile() throws {
    let view = PermissionGuideDragView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
    #expect(view.acceptsFirstMouse(for: nil))
    let board = NSPasteboard(name: NSPasteboard.Name("recall-guide-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    board.clearContents()
    #expect(board.writeObjects([app as NSURL]))
    #expect(board.types?.contains(.fileURL) == true)
    let read = board.readObjects(forClasses: [NSURL.self]) as? [URL]
    #expect(read?.first?.path == app.path)
}
