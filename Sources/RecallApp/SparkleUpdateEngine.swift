import Foundation
import RecallKit
import Sparkle

@MainActor
final class SparkleUpdateEngine: NSObject, UpdateEngine {
    private let bundle: Bundle
    private weak var owner: AppUpdater?
    private var made: (updater: SPUUpdater, driver: UpdateNowDriver)?

    init(bundle: Bundle, owner: AppUpdater) {
        self.bundle = bundle
        self.owner = owner
        super.init()
    }

    private var sparkle: SPUUpdater {
        if let made { return made.updater }
        let driver = UpdateNowDriver(
            standard: SPUStandardUserDriver(hostBundle: bundle, delegate: self)
        )
        driver.router.owner = owner
        let updater = SPUUpdater(
            hostBundle: bundle,
            applicationBundle: bundle,
            userDriver: driver,
            delegate: self
        )
        made = (updater, driver)
        return updater
    }

    var answer: Bool? {
        UserDefaults.standard.object(forKey: UpdateConsent.answerKey) as? Bool
    }

    var canCheckForUpdates: Bool { sparkle.canCheckForUpdates }

    var automaticallyChecksForUpdates: Bool {
        get { sparkle.automaticallyChecksForUpdates }
        set { sparkle.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyDownloadsUpdates: Bool {
        get { sparkle.automaticallyDownloadsUpdates }
        set { sparkle.automaticallyDownloadsUpdates = newValue }
    }

    func start() throws {
        try sparkle.start()
    }

    func checkForUpdates() {
        sparkle.checkForUpdates()
    }

    var holdsUpdateNowSession: Bool { made?.driver.router.isIntercepting ?? false }

    func beginUpdateNow() -> Bool {
        let updater = sparkle
        return made?.driver.begin(updater) ?? false
    }

    func cancelUpdateNow() {
        made?.driver.cancel()
    }
}

extension SparkleUpdateEngine: SPUUpdaterDelegate {
    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool {
        false
    }

    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        guard let owner else { return false }
        return owner.installReady(
            version: item.displayVersionString,
            install: immediateInstallHandler
        )
    }

    func updater(
        _ updater: SPUUpdater,
        shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        owner?.postponeRelaunch(version: item.displayVersionString, relaunch: installHandler)
            ?? false
    }

    func updater(
        _ updater: SPUUpdater,
        shouldProceedWithUpdate updateItem: SUAppcastItem,
        updateCheck: SPUUpdateCheck
    ) throws {
        guard updateCheck == .updatesInBackground,
            owner?.refusesInBackground(version: updateItem.versionString) == true
        else { return }
        throw UpdateWayBack.Failure.unavailable
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        owner?.relaunching()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        owner?.log("update stopped: \(error.localizedDescription)")
        owner?.relaunchFailed()
    }

    func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: (any Error)?
    ) {
        owner?.refresh()
    }
}

extension SparkleUpdateEngine: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        immediateFocus || owner?.showsOffers != true
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        owner?.offered(version: update.displayVersionString, shownBySparkle: handleShowingUpdate)
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        owner?.attended()
    }

    func standardUserDriverWillFinishUpdateSession() {
        owner?.attended()
    }
}

extension AppUpdater {
    static func live(bundle: Bundle = .main) -> AppUpdater {
        AppUpdater(
            availability: UpdateAvailability.check(
                info: bundle.infoDictionary ?? [:],
                bundle: bundle.bundleURL,
                environment: ProcessInfo.processInfo.environment,
                verificationLaunch: VerificationLaunch.marked
            )
        ) { SparkleUpdateEngine(bundle: bundle, owner: $0) }
    }
}
