import Foundation
import RecallKit
import RecallTestSupport
import Testing

@testable import RecallApp

private func report(
    _ accessibility: PermissionState,
    _ screenRecording: PermissionState,
    _ microphone: PermissionState
) -> PermissionReport {
    PermissionReport(
        accessibility: accessibility,
        screenRecording: screenRecording,
        microphone: microphone
    )
}

@Test func thereIsOneStepPerPermissionInOrder() {
    let steps = OnboardingStep.steps(for: report(.granted, .denied, .notAsked))
    #expect(steps.map(\.permission) == [.accessibility, .screenRecording, .microphone])
    #expect(steps.map(\.isDone) == [true, false, false])
    #expect(steps.map(\.buttonTitle) == ["Allowed", "Open System Settings…", "Allow…"])
}

@Test func onlyScreenRecordingWarnsAboutQuitAndReopen() {
    let steps = OnboardingStep.steps(for: report(.denied, .denied, .denied))
    #expect(steps.compactMap(\.note).count == 1)
    #expect(steps[1].note?.contains("Quit & Reopen") == true)
    #expect(steps.allSatisfy { !$0.why.isEmpty })
}

@Test func theWindowOpensOnFirstLaunchEvenWithEverythingGranted() {
    #expect(OnboardingRecord.shouldShow(record: nil, report: report(.granted, .granted, .granted)))
}

@Test func theWindowStaysAwayForSkippedPermissions() {
    let record = OnboardingRecord(skipped: [.microphone])
    #expect(
        !OnboardingRecord.shouldShow(record: record, report: report(.granted, .granted, .notAsked))
    )
    #expect(
        !OnboardingRecord.shouldShow(record: record, report: report(.granted, .granted, .granted))
    )
}

@Test func theWindowComesBackWhenAPermissionGoesMissing() {
    let record = OnboardingRecord(skipped: [.microphone])
    #expect(
        OnboardingRecord.shouldShow(record: record, report: report(.denied, .granted, .notAsked))
    )
}

@Test func theRecordRoundTripsAndIsPrivate() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-onboarding-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }

    #expect(OnboardingRecord.load(from: folder) == nil)
    try OnboardingRecord(skipped: [.screenRecording]).save(in: folder)

    #expect(OnboardingRecord.load(from: folder) == OnboardingRecord(skipped: [.screenRecording]))
    let path = OnboardingRecord.url(in: folder).path
    let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]
    #expect((mode as? NSNumber)?.intValue == 0o600)
}

@MainActor
@Test func allowingADeniedPermissionOpensItsSettingsPage() async {
    var opened: [URL] = []
    var asked: [Permission] = []
    let model = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService()),
        check: { report(.denied, .denied, .notAsked) },
        ask: { asked.append($0) },
        openSettings: { opened.append($0) }
    )

    await model.allow(.accessibility)
    #expect(asked == [.accessibility])
    #expect(opened == [Permission.accessibility.settingsURL].compactMap { $0 })

    await model.allow(.microphone)
    #expect(opened.count == 1)
    #expect(model.missing == [.accessibility, .screenRecording, .microphone])
}

@MainActor
@Test func theStepsTurnGreenOnRefresh() {
    var current = report(.denied, .denied, .notAsked)
    let model = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService()),
        check: { current },
        ask: { _ in },
        openSettings: { _ in }
    )
    #expect(model.missing.count == 3)

    current = report(.granted, .denied, .granted)
    model.refresh()
    #expect(model.missing == [.screenRecording])
}

@MainActor
@Test func theWelcomeWindowSaysWhenTheMenuBarIconIsNotShowing() {
    var shown: Bool? = false
    let model = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService()),
        check: { Permissions.current() },
        ask: { _ in },
        openSettings: { _ in },
        menuBarItemShown: { shown }
    )

    #expect(model.menuBarIconHidden)
    shown = true
    model.refresh()
    #expect(!model.menuBarIconHidden)
    shown = nil
    model.refresh()
    #expect(!model.menuBarIconHidden)
    #expect(MenuBarHint.welcomeLine.contains("behind « in the menu bar"))
}

@MainActor
@Test func verificationNoMicSkipsRequestsSettingsAndOnboarding() async {
    let permissions = Permission.requestable(omittingMicrophone: true)
    #expect(permissions == [.accessibility, .screenRecording])
    #expect(Permission.requestable(omittingMicrophone: false) == Permission.allCases)
    var asked: [Permission] = []
    var opened: [URL] = []
    var current = report(.granted, .notAsked, .denied)
    let model = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService()),
        permissions: permissions,
        check: { current },
        ask: { asked.append($0) },
        openSettings: { opened.append($0) }
    )
    #expect(model.steps.map(\.permission) == permissions)
    await model.allow(.microphone)
    #expect(asked.isEmpty)
    #expect(opened.isEmpty)
    let missing = await PermissionRequester.requestMissing(
        permissions: permissions,
        check: { current },
        ask: { permission in
            asked.append(permission)
            current.screenRecording = .granted
        },
        openSettings: { opened.append($0) }
    )
    #expect(asked == [.screenRecording])
    #expect(opened.isEmpty)
    #expect(missing.isEmpty)
    #expect(current.missing == [.microphone])
    model.refresh()
    #expect(model.steps.map(\.permission) == permissions)
    #expect(model.missing.isEmpty)
    let record = OnboardingRecord(skipped: [])
    #expect(!OnboardingRecord.shouldShow(record: record, report: current, permissions: permissions))
}

@MainActor
@Test func onboardingRequiresPermissionAndRetriesAfterGrant() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var current = report(.denied, .denied, .notAsked)
    let model = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService()),
        check: { current }
    )
    let control = RecordingControl(dataDirectory: directory)
    _ = try control.update { $0.paused = true }
    #expect(!model.requestRecording(in: directory))
    #expect(model.startError != nil)
    #expect(try control.read().paused)
    #expect(OnboardingRecord.load(from: directory) == nil)
    current = report(.granted, .denied, .notAsked)
    #expect(model.requestRecording(in: directory))
    #expect(model.startError == nil)
    #expect(try !control.read().paused)
    #expect(OnboardingRecord.load(from: directory)?.skipped == [.screenRecording, .microphone])
}

@MainActor
@Test func onboardingDoesNotReportSuccessWhenControlIsUnreadable() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService()),
        check: { report(.denied, .denied, .granted) }
    )
    let control = RecordingControl(dataDirectory: directory)
    try FileManager.default.createDirectory(at: control.fileURL, withIntermediateDirectories: true)
    #expect(!model.requestRecording(in: directory))
    #expect(model.startError != nil)
    try FileManager.default.removeItem(at: control.fileURL)
    #expect(model.requestRecording(in: directory))
    #expect(model.startError == nil)
    #expect(try !control.read().paused)
}

@MainActor
@Test func onboardingLeavesSpaceForTheTitleBarOnShortScreens() {
    #expect(OnboardingView.height(visible: 600) == 540)
    #expect(OnboardingView.height(visible: 720) == 660)
    #expect(OnboardingView.height(visible: 1080) == 680)
}
