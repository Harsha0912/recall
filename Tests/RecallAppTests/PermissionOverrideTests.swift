import Foundation
import RecallKit
import RecallTestSupport
import Testing

@testable import RecallApp

private let app = URL(fileURLWithPath: "/Applications/Recall.app")

private func version(_ major: Int, _ minor: Int, _ patch: Int = 0) -> OperatingSystemVersion {
    OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch)
}

@Test func bothListsHaveANewWayFrom27Point3On() {
    for old in [version(14, 8, 7), version(26, 6), version(27, 0), version(27, 2, 1)] {
        for permission in Permission.allCases {
            #expect(PermissionGuideModel.Way.into(permission, on: old) == .list)
        }
    }
    for new in [version(27, 3), version(27, 3, 1), version(27, 10), version(28, 0)] {
        #expect(PermissionGuideModel.Way.into(.accessibility, on: new) == .override)
        #expect(PermissionGuideModel.Way.into(.screenRecording, on: new) == .add)
        #expect(PermissionGuideModel.Way.into(.microphone, on: new) == .list)
    }
}

@MainActor
@Test(arguments: [
    (Permission.accessibility, PermissionGuideModel.Way.override),
    (.screenRecording, .add),
])
func theNewWaysNeverSpeakOfDragging(
    _ permission: Permission,
    _ way: PermissionGuideModel.Way
) {
    let model = PermissionGuideModel(
        permission: permission,
        bundle: app,
        name: "Recall",
        isTemporary: false,
        way: way
    )
    #expect(model.stage == .steps && !model.showsTile && !model.offersDragging)
    for stage in model.stages {
        let sample = model.sample(at: stage)
        let words = ([sample.title, sample.detail] + sample.steps).joined(separator: " ")
        #expect(sample.way == way)
        #expect(!words.localizedCaseInsensitiveContains("drag"))
        #expect(way == .add || !words.localizedCaseInsensitiveContains("switch"))
    }
    model.dragBegan()
    model.showDrag()
    #expect(model.stage == .steps)
    #expect(!model.steps[0].contains("−"))
    model.askToRemove()
    #expect(model.stage == .steps && model.steps[0].contains("−"))
    #expect(model.sample(at: .steps).steps == model.steps)
    model.askToReopen()
    #expect(model.stage == .reopen)
    model.askToRemove()
    model.askToOpenFromFinder()
    #expect(model.stage == .openFromFinder)
    model.askToRemove()
    #expect(model.stage == .steps)
}

@MainActor
@Test func theAnnouncementNamesTheButtonToChoose() {
    let model = PermissionGuideModel(
        permission: .accessibility,
        bundle: app,
        name: "Recall",
        isTemporary: false,
        way: .override
    )
    #expect(model.announcement.contains(OverrideWords.everyApp))
    #expect(model.steps.allSatisfy(model.announcement.contains))
}

@Test func thePanelStaysBesideTheWarningsWhenItCan() {
    let settings = CGRect(x: 400, y: 460, width: 715, height: 620)
    let screen = CGRect(x: 0, y: 0, width: 1920, height: 1200)
    func side(_ screen: CGRect, besideFirst: Bool) -> PermissionGuidePlacement.Side {
        PermissionGuidePlacement.fit(
            settings: settings,
            screen: screen,
            besideFirst: besideFirst,
            height: { $0 > 300 ? 235 : 390 }
        ).side
    }
    #expect(side(screen, besideFirst: false) == .below)
    #expect(side(screen, besideFirst: true) == .right)
    let narrow = CGRect(x: 390, y: 0, width: 735, height: 1200)
    #expect(side(narrow, besideFirst: true) == .below)
}

@MainActor
@Test func setupNeverSaysNothingIsLeftWithOnlySomeApps() {
    var some = true
    var microphone = PermissionState.granted
    let report = {
        PermissionReport(
            accessibility: .granted,
            screenRecording: .granted,
            microphone: microphone,
            readsOnlyChosenApps: some
        )
    }
    let model = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService()),
        permissions: Permission.allCases,
        check: report
    )
    model.isReturning = true
    #expect(model.returnSummary?.contains(OverrideWords.partial) == true)
    #expect(model.returnSummary?.contains("Accessibility") == false)
    #expect(model.returnSummary?.contains("Nothing is left") == false)
    #expect(model.missing.isEmpty)
    #expect(OnboardingAccess(report: report(), permissions: Permission.allCases).isPartial)

    microphone = .notAsked
    model.refresh()
    #expect(model.returnSummary?.contains(OverrideWords.partial) == true)
    #expect(model.returnSummary?.hasSuffix("if you want: Microphone.") == true)

    some = false
    microphone = .granted
    model.refresh()
    #expect(model.returnSummary?.hasSuffix("Nothing is left to allow.") == true)
    #expect(!OnboardingAccess(report: report(), permissions: Permission.allCases).isPartial)
}

@MainActor
@Test func theOldWayStillStartsWithDragging() {
    let model = PermissionGuideModel(
        permission: .accessibility,
        bundle: app,
        name: "Recall",
        isTemporary: false
    )
    #expect(model.stage == .drag && model.showsTile)
    model.showSteps()
    #expect(model.offersDragging)
    model.showDrag()
    #expect(model.stage == .drag)
}

@MainActor
@Test func theMenuSaysWhenOnlySomeAppsAreRead() {
    let line = MenuEntry.button(
        MenuButton(title: OverrideWords.menu, action: .settings(.permissions))
    )
    var state = MenuState()
    state.isDatabaseOpen = true
    state.lastTick = .recording
    #expect(!MenuModel.entries(for: state).contains(line))
    state.readsOnlyChosenApps = true
    #expect(MenuModel.entries(for: state).contains(line) == (state.phase == .recording))
    #expect(state.phase == .recording)
    state.control.paused = true
    #expect(!MenuModel.entries(for: state).contains(line))
}

@MainActor
@Test func onlyFullAccessIsCalledGranted() throws {
    func step(_ state: PermissionState, some: Bool = false) throws -> OnboardingStep {
        let report = PermissionReport(
            accessibility: state,
            screenRecording: .granted,
            microphone: .granted,
            readsOnlyChosenApps: some
        )
        return try #require(
            OnboardingStep.steps(for: report, bundle: app, way: { _ in .override }).first
        )
    }
    let full = try step(.granted)
    #expect(full.isComplete && full.buttonTitle == "Granted" && full.note == nil)
    let some = try step(.granted, some: true)
    #expect(some.isDone && !some.isComplete && some.buttonTitle != "Granted")
    #expect(some.note == OverrideWords.partial && some.movedNote == OverrideWords.partial)
    let none = try step(.denied)
    #expect(!none.isDone && none.note == OverrideWords.before)
    #expect(none.movedNote == OverrideWords.before)
}

@MainActor
@Test func aPersonWithSomeAppsGetsTheStepsAndKeepsTheirAccess() async {
    let guide = PermissionGuide()
    defer { guide.close() }
    var partial = true
    let cleared = Counter()
    guide.schedules = false
    guide.displays = false
    guide.bundle = app
    guide.isTemporary = { _ in false }
    guide.openSettings = { _ in }
    guide.isGranted = { _ in true }
    guide.isPartial = { _ in partial }
    guide.way = { _ in .override }
    guide.clearOldEntry = { _, _ in
        cleared.add()
        return .cleared
    }
    await guide.begin(.accessibility)
    #expect(guide.model?.stage == .steps && cleared.count == 0)
    #expect(guide.model?.removesFirst == true)

    partial = false
    guide.update()
    #expect(!guide.isOpen)
}

@MainActor
@Test func choosingOnlySomeAppsWhileThePanelIsOpenChangesItsSteps() {
    let guide = PermissionGuide()
    defer { guide.close() }
    var granted = false
    var time: TimeInterval = 100
    guide.schedules = false
    guide.displays = false
    guide.bundle = app
    guide.isTemporary = { _ in false }
    guide.openSettings = { _ in }
    guide.isGranted = { _ in granted }
    guide.isPartial = { _ in granted }
    guide.way = { _ in .override }
    guide.desktop = {
        PermissionGuideDesktop(settings: CGRect(x: 400, y: 260, width: 715, height: 620))
    }
    guide.now = { time }
    guide.open(.accessibility)
    #expect(guide.model?.removesFirst == false)

    granted = true
    time += 2
    guide.update()
    #expect(guide.isOpen && guide.model?.removesFirst == true)
}

@MainActor
@Test func aLateAnswerNeverHidesHowToAllowEveryApp() async {
    for outcome in [PermissionEntry.Outcome.alreadyAllowed, .openFromFinder] {
        let guide = PermissionGuide()
        defer { guide.close() }
        let access = Counter()
        guide.schedules = false
        guide.displays = false
        guide.bundle = app
        guide.isTemporary = { _ in false }
        guide.openSettings = { _ in access.add() }
        guide.isGranted = { _ in access.count > 0 }
        guide.isPartial = { _ in access.count > 0 }
        guide.way = { _ in .override }
        guide.clearOldEntry = { _, _ in outcome }
        await guide.begin(.accessibility)
        #expect(guide.model?.stage == .steps && guide.model?.removesFirst == true)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}
