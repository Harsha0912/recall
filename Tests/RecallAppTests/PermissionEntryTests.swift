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
    identifier: String? = "com.example.recall",
    isRelease: Bool = true,
    ownsItsRequests: Bool = true,
    isAlone: Bool = true
) -> PermissionEntry {
    PermissionEntry(
        identifier: identifier,
        isRelease: { isRelease },
        ownsItsRequests: { ownsItsRequests },
        isAlone: { isAlone },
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

@Test func aTestCopyACopyOpenedByAToolOrASecondCopyClearsNothing() {
    let calls = Calls()
    #expect(entry(calls, fresh: false, isRelease: false).clear(.accessibility) == .failed)
    #expect(entry(calls, fresh: false, ownsItsRequests: false).clear(.accessibility) == .failed)
    #expect(entry(calls, fresh: false, isAlone: false).clear(.accessibility) == .failed)
    #expect(calls.all.isEmpty)
    #expect(PermissionEntry.live.clear(.accessibility) == .failed)
}

@Test func onlyACopyThatMacOSOpenedAnswersForItself() {
    let id = "com.example.recall"
    func opened(_ service: String?, parent: pid_t = 1, id: String? = id) -> Bool {
        PermissionEntry.openedByMacOS(
            id,
            parent: parent,
            environment: service.map { ["XPC_SERVICE_NAME": $0] } ?? [:]
        )
    }
    #expect(opened("application.com.example.recall.12.34"))
    #expect(!opened("application.com.example.recall.12.34", parent: 400))
    #expect(!opened("application.com.apple.Terminal.12.34"))
    #expect(!opened("application.com.example.recaller.12.34"))
    #expect(!opened("0"))
    #expect(!opened(nil))
    #expect(!opened("application.com.example.recall.12.34", id: nil))
}

@Test func aClearThatIsNoLongerWantedStopsBeforeTheReset() {
    let calls = Calls()
    #expect(entry(calls, fresh: false).clear(.accessibility) { false } == .failed)
    #expect(calls.all == ["check accessibility"])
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
    guide.clearOldEntry = { permission, _ in
        calls.add("clear \(permission.rawValue)")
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
@Test func allowStillClearsWhenThePanelWasOpenedAnotherWay() async {
    let calls = Calls()
    let guide = guide(.cleared, calls: calls)
    guide.open(.accessibility)
    await guide.begin(.accessibility)
    #expect(calls.all == ["settings", "clear accessibility", "settings"])
    #expect(guide.model?.stage == .drag)
    #expect(guide.model?.hasTriedClearing == true)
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
    guide.model?.dragEnded(accepted: false, overSettings: false)
    #expect(guide.model?.stage == .removeFirst)
    guide.model?.showSteps()
    guide.model?.showDrag()
    #expect(guide.model?.stage == .removeFirst)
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
@Test func endingSetupWhileClearingStopsTheResetAndOpensNothing() async {
    let calls = Calls()
    let step = OSAllocatedUnfairLock(initialState: 0)
    let guide = guide(.cleared, calls: calls)
    guide.clearOldEntry = { _, isStillWanted in
        step.withLock { $0 = 1 }
        let end = Date() + 5
        while step.withLock({ $0 }) < 2, Date() < end { Thread.sleep(forTimeInterval: 0.01) }
        calls.add(isStillWanted() ? "reset" : "stopped")
        return .cleared
    }
    let begun = Task { await guide.begin(.accessibility) }
    while step.withLock({ $0 }) < 1 { await Task.yield() }
    guide.close()
    await guide.begin(.accessibility)
    step.withLock { $0 = 2 }
    await begun.value
    #expect(guide.model == nil)
    #expect(calls.all == ["stopped"])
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

@Test func theMoveIsNoticedOnlyWhenAPermissionThatWasNotSkippedIsMissing() {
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
        _ record: OnboardingRecord?,
        report: PermissionReport = none,
        isRelease: Bool = true
    ) -> Bool {
        PermissionReturn.hasMoved(record: record, report: report, isRelease: isRelease)
    }
    #expect(moved(OnboardingRecord(skipped: [])))
    #expect(moved(OnboardingRecord(skipped: [.accessibility, .microphone])))
    #expect(!moved(OnboardingRecord(skipped: [.accessibility, .screenRecording])))
    #expect(!moved(OnboardingRecord(skipped: []), report: all))
    #expect(!moved(OnboardingRecord(skipped: [], isRelease: true)))
    #expect(!moved(OnboardingRecord(skipped: []), isRelease: false))
    #expect(!moved(nil))
}

@Test func aSetupRecordFromBeforeTheMoveStillReads() throws {
    let old = Data(#"{"skipped":["microphone"]}"#.utf8)
    let record = try JSONDecoder().decode(OnboardingRecord.self, from: old)
    #expect(record == OnboardingRecord(skipped: [.microphone]))
    #expect(record.isRelease == nil)
}
