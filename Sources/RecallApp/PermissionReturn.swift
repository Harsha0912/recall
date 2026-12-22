import AppKit
import RecallKit

enum PermissionReturn {
    static let patience: TimeInterval = 300

    static func isReturn(
        previous: AppStatus?,
        record: OnboardingRecord?,
        report: PermissionReport,
        isSettingsOpen: Bool,
        isLoginLaunch: Bool,
        now: Date = Date()
    ) -> Bool {
        guard isSettingsOpen, !isLoginLaunch, report.screenRecording == .granted, let previous
        else { return false }
        let age = now.timeIntervalSince(previous.writtenAt)
        guard age >= -1, age <= patience else { return false }
        return previous.screenRecording != .granted || (record == nil)
    }

    static func hasMoved(
        previous: AppStatus?,
        record: OnboardingRecord?,
        report: PermissionReport,
        isRelease: @autoclosure () -> Bool = SignedUpdateIdentity.isRelease
    ) -> Bool {
        guard record != nil, let previous, previous.isRelease != true else { return false }
        let lost =
            (previous.accessibilityTrusted && report.accessibility != .granted)
            || (previous.screenRecording == .granted && report.screenRecording != .granted)
        return lost && isRelease()
    }

    @MainActor
    static func current(
        previous: AppStatus?,
        record: OnboardingRecord?,
        report: PermissionReport
    ) -> Bool {
        isReturn(
            previous: previous,
            record: record,
            report: report,
            isSettingsOpen: !NSRunningApplication.runningApplications(
                withBundleIdentifier: PermissionGuideDesktop.settingsBundle
            ).isEmpty,
            isLoginLaunch: isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent)
        )
    }

    static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
                == OSType(keyAELaunchedAsLogInItem)
    }
}
