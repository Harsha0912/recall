import AppKit
import RecallKit
import Testing
import os

@testable import RecallApp

private final class Calls: Sendable {
    private let made = OSAllocatedUnfairLock<[String]>(initialState: [])
    var all: [String] { made.withLock { $0 } }
    func add(_ call: String) { made.withLock { $0.append(call) } }
}

private func entry(
    _ calls: Calls,
    fresh: Bool?,
    resets: Bool = true,
    identifier: String? = "com.example.recall"
) -> PermissionEntry {
    PermissionEntry(
        identifier: identifier,
        freshCheck: {
            calls.add("check \($0.rawValue)")
            return fresh
        },
        reset: {
            calls.add("reset \($0) \($1)")
            return resets
        }
    )
}

@Test func anOldEntryIsClearedOnlyForItsOwnAppAndPermission() {
    let calls = Calls()
    #expect(entry(calls, fresh: false).clear(.accessibility) == .cleared)
    #expect(entry(calls, fresh: false).clear(.screenRecording) == .cleared)
    #expect(
        calls.all == [
            "check accessibility", "reset Accessibility com.example.recall",
            "check screenRecording", "reset ScreenCapture com.example.recall",
        ]
    )
}

@Test(arguments: [Permission.accessibility, .screenRecording])
func aPermissionThatWorksInAFreshProcessIsNeverCleared(_ permission: Permission) {
    let calls = Calls()
    #expect(entry(calls, fresh: true).clear(permission) == .alreadyAllowed)
    #expect(calls.all == ["check \(permission.rawValue)"])
}

@Test func withoutAClearAnswerNothingIsCleared() {
    let calls = Calls()
    #expect(entry(calls, fresh: nil).clear(.screenRecording) == .failed)
    #expect(calls.all == ["check screenRecording"])
}

@Test func theMicrophoneAndAnAppWithoutAnIdentifierAreLeftAlone() {
    let calls = Calls()
    #expect(entry(calls, fresh: false).clear(.microphone) == .failed)
    #expect(entry(calls, fresh: false, identifier: nil).clear(.accessibility) == .failed)
    #expect(entry(calls, fresh: false, identifier: "").clear(.accessibility) == .failed)
    #expect(calls.all.isEmpty)
}

@Test func aFailedClearIsReported() {
    #expect(entry(Calls(), fresh: false, resets: false).clear(.accessibility) == .failed)
}

@Test func theFreshProcessAnswersOnlyTheExactQuestion() {
    let report = PermissionReport(
        accessibility: .denied,
        screenRecording: .granted,
        microphone: .notAsked
    )
    func answer(_ arguments: String...) -> String? {
        PermissionEntry.runCheckIfNeeded(arguments: ["RecallApp"] + arguments) { report }
    }
    #expect(answer() == nil)
    #expect(answer("--other") == nil)
    #expect(answer(PermissionEntry.checkFlag, "accessibility") == "denied")
    #expect(answer(PermissionEntry.checkFlag, "screenRecording") == "granted")
    #expect(answer(PermissionEntry.checkFlag) == "")
    #expect(answer(PermissionEntry.checkFlag, "everything") == "")
}

@Test func aToolThatHangsOrIsMissingGivesNoAnswer() {
    let echo = PermissionEntry.run(URL(filePath: "/bin/echo"), ["granted"])
    #expect(echo?.output == "granted")
    #expect(echo?.status == 0)
    #expect(PermissionEntry.run(URL(filePath: "/usr/bin/false"), [])?.status == 1)
    #expect(PermissionEntry.run(URL(filePath: "/bin/sleep"), ["30"], patience: 0.2) == nil)
    #expect(PermissionEntry.run(URL(filePath: "/no/such/tool"), []) == nil)
}

@MainActor
private func guide(
    _ outcome: PermissionEntry.Outcome,
    calls: Calls,
    granted: Bool = false,
    temporary: Bool = false
) -> PermissionGuide {
    let guide = PermissionGuide()
    guide.schedules = false
    guide.bundle = URL(filePath: "/Applications/Recall.app")
    guide.isTemporary = { _ in temporary }
    guide.isGranted = { _ in granted }
    guide.openSettings = { _ in calls.add("settings") }
    guide.clearOldEntry = {
        calls.add("clear \($0.rawValue)")
        return outcome
    }
    return guide
}

@MainActor
@Test func allowClearsTheOldEntryBeforeTheListOpens() async {
    let calls = Calls()
    let guide = guide(.cleared, calls: calls)
    await guide.begin(.accessibility)
    #expect(calls.all == ["clear accessibility", "settings"])
    #expect(guide.model?.stage == .drag)
    await guide.begin(.accessibility)
    #expect(calls.all == ["clear accessibility", "settings", "settings"])
}

@MainActor
@Test func ifClearingFailsThePanelSaysToRemoveTheOldEntryFirst() async {
    let guide = guide(.failed, calls: Calls())
    await guide.begin(.screenRecording)
    #expect(guide.model?.stage == .removeFirst)
    #expect(guide.model?.title == "Remove the old Recall first")
    #expect(guide.model?.detail.contains("click −") == true)
    #expect(guide.model?.showsTile == true)
    guide.model?.dragBegan()
    guide.model?.dragEnded(accepted: true, overSettings: true)
    #expect(guide.model?.stage == .dropped)
}

@MainActor
@Test func ifMacOSAlreadyAllowsItThePanelSaysToReopen() async {
    let guide = guide(.alreadyAllowed, calls: Calls())
    await guide.begin(.screenRecording)
    #expect(guide.model?.stage == .reopen)
    #expect(guide.model?.showsTile == false)
    guide.model?.dragBegan()
    #expect(guide.model?.stage == .reopen)
}

@MainActor
@Test func endingSetupWhileClearingOpensNothing() async {
    let calls = Calls()
    let started = OSAllocatedUnfairLock(initialState: false)
    let guide = guide(.cleared, calls: calls)
    guide.clearOldEntry = { _ in
        started.withLock { $0 = true }
        Thread.sleep(forTimeInterval: 0.2)
        return .cleared
    }
    let begun = Task { await guide.begin(.accessibility) }
    while !started.withLock({ $0 }) { await Task.yield() }
    guide.close()
    await begun.value
    #expect(guide.model == nil)
    #expect(calls.all.isEmpty)
}

@MainActor
@Test func nothingIsClearedForAWorkingPermissionTheMicrophoneOrATemporaryCopy() async {
    let calls = Calls()
    await guide(.cleared, calls: calls, granted: true).begin(.accessibility)
    await guide(.cleared, calls: calls).begin(.microphone)
    await guide(.cleared, calls: calls, temporary: true).begin(.accessibility)
    guide(.cleared, calls: calls).open(.accessibility)
    #expect(calls.all == ["settings", "settings", "settings", "settings"])
}

private func status(
    accessibility: Bool,
    screen: PermissionState,
    release: Bool? = nil
) -> AppStatus {
    var status = AppStatus(
        pid: 1,
        version: "1.0.0",
        accessibilityTrusted: accessibility,
        state: .recording,
        writtenAt: Date(),
        screenRecording: screen
    )
    status.isRelease = release
    return status
}

@Test func theMoveIsNoticedOnlyWhenAccessWorkedBeforeInAnotherKindOfCopy() {
    let record = OnboardingRecord(skipped: [])
    let none = PermissionReport(
        accessibility: .denied,
        screenRecording: .denied,
        microphone: .notAsked
    )
    let all = PermissionReport(
        accessibility: .granted,
        screenRecording: .granted,
        microphone: .granted
    )
    func moved(
        _ previous: AppStatus?,
        record: OnboardingRecord? = record,
        report: PermissionReport = none,
        isRelease: Bool = true
    ) -> Bool {
        PermissionReturn.hasMoved(
            previous: previous,
            record: record,
            report: report,
            isRelease: isRelease
        )
    }
    #expect(moved(status(accessibility: true, screen: .denied)))
    #expect(moved(status(accessibility: false, screen: .granted)))
    #expect(!moved(status(accessibility: false, screen: .denied)))
    #expect(!moved(status(accessibility: true, screen: .granted), report: all))
    #expect(!moved(status(accessibility: true, screen: .granted, release: true)))
    #expect(!moved(status(accessibility: true, screen: .granted), isRelease: false))
    #expect(!moved(status(accessibility: true, screen: .granted), record: nil))
    #expect(!moved(nil))
}

@Test func anOlderStatusFileStillReads() throws {
    let encoder = JSONEncoder()
    let old = try encoder.encode(status(accessibility: true, screen: .granted))
    #expect(!String(decoding: old, as: UTF8.self).contains("isRelease"))
    #expect(try JSONDecoder().decode(AppStatus.self, from: old).isRelease == nil)
}
