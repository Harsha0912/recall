import RecallKit

extension MeetingController {
    func needsLock(_ session: LifecycleCoordinator.SessionEvidence, running: Bool) -> Bool {
        configured && running && session == .needsCalibration
    }
}

extension AppDelegate {
    var meetingNeedsLock: Bool {
        guard #available(macOS 14.2, *), meetingPreferencesEnabled else { return false }
        return meetings.needsLock(
            lifecycleCoordinator.sessionEvidence,
            running: lifecycleCoordinator.running
        )
    }
}
