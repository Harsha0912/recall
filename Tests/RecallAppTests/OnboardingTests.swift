import AppKit
import Foundation
import RecallKit
import RecallTestSupport
import SwiftUI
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

@MainActor
@Test(arguments: [false, true])
func olderCheck753WelcomeFitsAShortScreen(hiddenIcon: Bool) {
    let model = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService()),
        check: { report(.denied, .denied, .notAsked) },
        menuBarItemShown: { !hiddenIcon }
    )
    let view = OnboardingView(
        model: model,
        claudeCommand: "claude mcp add recall",
        runConnect: { _ in .added },
        onSkip: {},
        onFinish: {}
    )
    let height = NSHostingController(rootView: view)
        .sizeThatFits(in: CGSize(width: 560, height: 10_000)).height
    #expect(height + 28 <= 720, "welcome height \(height) hidden icon \(hiddenIcon)")
}
