import AppKit
import RecallCore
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
        record: OnboardingRecord?,
        report: PermissionReport,
        isRelease: @autoclosure () -> Bool = SignedUpdateIdentity.isRelease
    ) -> Bool {
        guard let record, record.isRelease != true else { return false }
        let lost = report.missing.contains {
            PermissionEntry.services[$0] != nil && !record.skipped.contains($0)
        }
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

    static func isOpenedByPerson(
        previous: AppStatus?,
        build: AppBuildStamp?,
        isLoginLaunch: Bool,
        isUpdateLaunch: Bool,
        version: String = RecallVersion.current,
        now: Date = Date()
    ) -> Bool {
        guard !isLoginLaunch, !isUpdateLaunch else { return false }
        guard let previous else { return true }
        let age = now.timeIntervalSince(previous.writtenAt)
        guard age >= -1, age <= patience else { return true }
        return previous.version == version && previous.buildStamp == build
    }

    static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
                == OSType(keyAELaunchedAsLogInItem)
    }
}
