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

@Test func theListsAreExplainedWithoutDraggingAndOnlyScreenRecordingMayReopen() {
    let steps = OnboardingStep.steps(for: report(.denied, .denied, .denied))
    #expect(steps.map { $0.note?.contains("click +") == true } == [true, true, false])
    #expect(steps.map { $0.note?.contains("Quit & Reopen") == true } == [false, true, false])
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
@Test func allowingAccessShowsTheDragHelperAndOnlyTheMicrophoneIsAsked() async {
    var opened: [URL] = []
    var asked: [Permission] = []
    var guided: [Permission] = []
    var ended = 0
    let model = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService()),
        check: { report(.denied, .denied, .notAsked) },
        ask: { asked.append($0) },
        openSettings: { opened.append($0) },
        guide: { guided.append($0) },
        endGuide: { ended += 1 }
    )

    await model.allow(.accessibility)
    await model.allow(.screenRecording)
    #expect(guided == [.accessibility, .screenRecording])
    #expect(asked.isEmpty)
    #expect(opened.isEmpty)

    #expect(ended == 0)
    await model.allow(.microphone)
    #expect(ended == 1)
    #expect(asked == [.microphone])
    #expect(guided.count == 2)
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
    var guided: [Permission] = []
    let missing = await PermissionRequester.requestMissing(
        permissions: permissions,
        check: { current },
        ask: { asked.append($0) },
        openSettings: { opened.append($0) },
        guide: { guided.append($0) }
    )
    #expect(asked.isEmpty)
    #expect(opened.isEmpty)
    #expect(guided == [.screenRecording])
    #expect(missing == [.screenRecording])
    current.screenRecording = .granted
    #expect(current.missing == [.microphone])
    model.refresh()
    #expect(model.steps.map(\.permission) == permissions)
    #expect(model.missing.isEmpty)
    let record = OnboardingRecord(skipped: [])
    #expect(!OnboardingRecord.shouldShow(record: record, report: current, permissions: permissions))
}

@MainActor @Test func aFailedLoginSettingSaysWhatHappenedAndStaysOff() {
    let refused = CocoaError(.fileWriteNoPermission)
    let model = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService(registerError: refused)),
        permissions: [],
        check: {
            PermissionReport(accessibility: .denied, screenRecording: .denied, microphone: .denied)
        },
        ask: { _ in },
        openSettings: { _ in }
    )
    model.setStartsAtLogin(true)
    #expect(!model.startsAtLogin)
    #expect(
        model.loginItemMessage
            == "Recall couldn’t change this setting. \(refused.localizedDescription)"
    )
}
