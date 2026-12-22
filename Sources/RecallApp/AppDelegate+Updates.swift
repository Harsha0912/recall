import AppKit
import RecallKit
import RecallServer
import RecallStorage

extension AppDelegate {
    func wireAppUpdater() {
        let updater = appUpdater
        updater.verifySigning = { done in
            let bundle = Bundle.main.bundleURL
            Task.detached(priority: .userInitiated) {
                let status = SignedUpdateIdentity.check(bundle: bundle)
                await done(status)
            }
        }
        updater.libraryUnavailable = { [unowned self] in
            controller.state.openFailure != nil && context == nil
        }
        updater.measureLibrary = { [unowned self] cutoff, done in
            guard let database = context?.database else {
                done(nil)
                return
            }
            Task.detached(priority: .userInitiated) {
                let proof = try? UpdateLibraryProof(
                    schema: database.schemaVersion(),
                    history: database.holdsHistory(before: cutoff)
                )
                await done(proof)
            }
        }
        guard updater.isAvailable else {
            if case .unavailable(let reason) = updater.availability {
                logger.log("signed updates off: \(String(describing: reason), privacy: .public)")
            }
            return
        }
        updater.mayStart = { [unowned self] in
            !awayGate.isAway && !controller.state.isAsleep
                && OnboardingRecord.load(from: dataDirectory) != nil
        }
        var quiet = UpdateClientWindow()
        updater.appWait = { [unowned self] in
            let busy =
                localServer?.hasActiveRequests == true || visualSharing.hasActiveRequests
                || remoteAccess.hasActiveRequests
            let settled = quiet.ready(busy: busy, at: .now)
            if let reason = updateRelaunchWait() { return reason }
            if busy { return .held(.clientRequest) }
            guard settled else {
                Task { @MainActor [weak appUpdater] in
                    try? await Task.sleep(for: .milliseconds(400))
                    appUpdater?.tick()
                }
                return .checkingClients
            }
            return nil
        }
        updater.idleSeconds = { ScreenTextSource.secondsSinceLastInput() }
        updater.interacting = {
            NSApp.modalWindow != nil
                || NSApp.windows.contains {
                    $0.isVisible
                        && ($0.styleMask.contains(.titled)
                            || ($0 as? SearchWindow)?.model?.settings != nil)
                }
        }
        updater.freeBytes = {
            let values = try? Bundle.main.bundleURL.deletingLastPathComponent().resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey]
            )
            return values?.volumeAvailableCapacityForImportantUsage
        }
        updater.showsOffers = true
        updater.log = { [logger] line in logger.log("\(line, privacy: .public)") }
        updater.tick()
    }

    func updateRelaunchWait() -> UpdateWait? {
        let state = controller.state
        if awayGate.isAway || state.isAway || state.isAsleep { return .locked }
<<<<<<< 25d2668bc225ba64373d74c4fcabb21fca34e7de
        return meetings.updateWait(
            callMode: state.control.callMode,
            onCall: UpdateCallCheck().onCall,
            backupRemoval: state.backupRemovalPending,
            libraryOpen: context != nil,
            libraryFailed: state.openFailure != nil,
            workIdle: updateWorkIdle()
        )
=======
        if state.control.callMode || meetings.status.inCall { return .inCall }
        if state.backupRemovalPending { return .backupRemoval }
        if isStarting { return .busy }
        if state.openFailure != nil, context == nil { return .startupFailed }
        guard context != nil else { return .busy }
        return updateWorkIdle() ? nil : .busy
>>>>>>> 91a453ccf9175b016e8b5659c0810b225c2c82b7
    }
}
