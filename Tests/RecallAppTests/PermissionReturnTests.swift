import AppKit
import RecallKit
import RecallTestSupport
import Testing

@testable import RecallApp

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func status(_ screen: PermissionState?, secondsAgo: TimeInterval) -> AppStatus {
    AppStatus(
        pid: 1,
        version: "1",
        accessibilityTrusted: true,
        state: .paused,
        writtenAt: now.addingTimeInterval(-secondsAgo),
        screenRecording: screen
    )
}

private func report(_ screen: PermissionState) -> PermissionReport {
    PermissionReport(accessibility: .granted, screenRecording: screen, microphone: .notAsked)
}

private func returns(
    _ previous: AppStatus?,
    record: OnboardingRecord? = OnboardingRecord(skipped: []),
    screen: PermissionState = .granted,
    isSettingsOpen: Bool = true,
    isLoginLaunch: Bool = false
) -> Bool {
    PermissionReturn.isReturn(
        previous: previous,
        record: record,
        report: report(screen),
        isSettingsOpen: isSettingsOpen,
        isLoginLaunch: isLoginLaunch,
        now: now
    )
}

@Test func recallComesBackAfterScreenAccessWasTurnedOn() {
    #expect(returns(status(.denied, secondsAgo: 20)))
    #expect(returns(status(.denied, secondsAgo: 20), record: nil))
    #expect(returns(status(.granted, secondsAgo: 20), record: nil))
}

@Test func anOrdinaryStartNeverBringsTheWindowBack() {
    #expect(!returns(nil))
    #expect(!returns(status(.denied, secondsAgo: 20), isSettingsOpen: false))
    #expect(!returns(status(.granted, secondsAgo: 20)))
    #expect(!returns(status(.granted, secondsAgo: 20), record: nil, isSettingsOpen: false))
    #expect(!returns(status(.denied, secondsAgo: 3_600)))
    #expect(!returns(status(.denied, secondsAgo: -3_600)))
    #expect(!returns(status(.denied, secondsAgo: 20), screen: .denied))
    #expect(!returns(status(.denied, secondsAgo: 20), isLoginLaunch: true))
}

@Test func aLoginLaunchIsReadFromTheOpenEvent() {
    func event(_ property: Int?) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEOpenApplication),
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        if let property {
            event.setParam(
                NSAppleEventDescriptor(enumCode: OSType(property)),
                forKeyword: AEKeyword(keyAEPropData)
            )
        }
        return event
    }
    #expect(PermissionReturn.isLoginLaunch(event(Int(keyAELaunchedAsLogInItem))))
    #expect(!PermissionReturn.isLoginLaunch(event(nil)))
    #expect(!PermissionReturn.isLoginLaunch(nil))
}

@MainActor
@Test func theWindowSaysWhatIsDoneAndWhatIsLeft() {
    var current = report(.granted)
    let model = OnboardingModel(
        loginItem: LoginItem(service: FakeLoginItemService()),
        permissions: Permission.allCases,
        check: { current },
        ask: { _ in },
        openSettings: { _ in }
    )
    #expect(model.returnSummary == nil)
    model.isReturning = true
    #expect(
        model.returnSummary
            == "Accessibility and Screen & System Audio Recording are on. "
            + "Left to allow, if you want: Microphone."
    )
    current.microphone = .granted
    model.refresh()
    #expect(model.returnSummary?.hasSuffix("Nothing is left to allow.") == true)
    current = PermissionReport(
        accessibility: .denied,
        screenRecording: .granted,
        microphone: .granted
    )
    model.refresh()
    #expect(model.returnSummary?.contains("Left to allow, if you want: Accessibility.") == true)
}
