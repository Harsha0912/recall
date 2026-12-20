import Foundation
import Testing

@testable import RecallApp

private struct StartFailure: Error {}

@MainActor
private final class FakeEngine: UpdateEngine {
    var answer: Bool?
    var canCheckForUpdates = true
    var automaticallyChecksForUpdates = false {
        didSet {
            answer = automaticallyChecksForUpdates
            changedBeforeStart = changedBeforeStart || starts == 0
        }
    }
    var automaticallyDownloadsUpdates = false {
        didSet { changedBeforeStart = changedBeforeStart || starts == 0 }
    }
    var changedBeforeStart = false
    var failsToStart = false
    var starts = 0
    var checks = 0

    func start() throws {
        if failsToStart { throw StartFailure() }
        starts += 1
    }

    func checkForUpdates() {
        checks += 1
    }
}

@MainActor
private final class Rig {
    let engine = FakeEngine()
    var made = 0
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var mayStart = false
    var wait: UpdateWait?
    var idle: TimeInterval = 0
    var interacting = false
    var installs = 0
    var relaunches = 0

    func make() -> AppUpdater {
        make(.ready(feed: UpdaterFixture.feed))
    }

    func make(_ availability: UpdateAvailability) -> AppUpdater {
        let updater = AppUpdater(availability: availability, clock: { self.now }) { _ in
            self.made += 1
            return self.engine
        }
        updater.mayStart = { self.mayStart }
        updater.appWait = { self.wait }
        updater.idleSeconds = { self.idle }
        updater.interacting = { self.interacting }
        return updater
    }

    func download(_ updater: AppUpdater, version: String = "2.0") {
        let accepted = updater.installReady(version: version, install: { self.installs += 1 })
        #expect(accepted)
    }
}

private enum UpdaterFixture {
    static let feed =
        URL(string: "https://updates.example.com/appcast.xml") ?? URL(fileURLWithPath: "/")
    static let key = Data((1...32).map { UInt8($0) }).base64EncodedString()
    static let app = URL(fileURLWithPath: "/Applications/Recall.app")

    static var info: [String: Any] {
        [
            "SUFeedURL": feed.absoluteString,
            "SUPublicEDKey": key,
            "SUVerifyUpdateBeforeExtraction": true,
            "SURequireSignedFeed": true,
            "SUSignedFeedFailureExpirationInterval": 0,
            "SUAutomaticallyUpdate": false,
            "SUEnableAutomaticChecks": false,
        ]
    }

    static func check(
        _ change: (inout [String: Any]) -> Void,
        bundle: URL = app,
        environment: [String: String] = [:],
        verificationLaunch: Bool = false
    ) -> UpdateAvailability {
        var info = info
        change(&info)
        return UpdateAvailability.check(
            info: info,
            bundle: bundle,
            environment: environment,
            verificationLaunch: verificationLaunch
        )
    }
}

struct DownloadLaunchTests {
    private static var preview: [String: Any] {
        [
            "CFBundleIdentifier": "io.github.harsha0912.recall",
            "CFBundleExecutable": "RecallApp",
        ]
    }

    private func location(
        _ path: String,
        readOnly: Bool = true,
        link: String? = "/Applications",
        info: [String: Any] = DownloadLaunchTests.preview
    ) -> DownloadLaunch? {
        let expectedLink = String(path.dropLast("Recall.app".count)) + "Applications"
        return DownloadLaunch.location(
            info: info,
            bundle: URL(filePath: path, directoryHint: .isDirectory),
            isReadOnly: { _ in readOnly },
            linkDestination: { $0.path == expectedLink ? link : nil }
        )
    }

    @Test func recognizesTheDiskImageWithOrWithoutAnUpdateFeed() {
        let shipping = Self.preview.merging(UpdaterFixture.info) { _, new in new }
        let duplicate = "/Volumes/Recall 1.0 2/Recall.app"
        #expect(location("/Volumes/Recall/Recall.app") == .diskImage)
        #expect(location("/Volumes/Recall 1.0.0-rc.4/Recall.app") == .diskImage)
        #expect(location("/Volumes/Recall 1.0/Recall.app", info: shipping) == .diskImage)
        #expect(location(duplicate) == .diskImage)
        #expect(location(duplicate, link: nil) == nil)
        #expect(location(duplicate, link: "/Volumes/External/Applications") == nil)
        #expect(location(duplicate, readOnly: false) == nil)
        #expect(DownloadLaunch.diskImage.directions.contains("eject"))
        #expect(DownloadLaunch.diskImage.directions.contains("existing copy"))
    }

    @Test func installedCopiesStayUsableOnOtherVolumes() {
        for path in [
            "/Applications/Recall.app", "/Users/example/Applications/Recall.app",
            "/workspace/build/Recall.app", "/Volumes/Recall Backup/build/Recall.app",
            "/Volumes/External/Recall.app", "/Volumes/Managed/Applications/Recall.app",
            "/Volumes/RecallBackup/Recall.app",
            "/Volumes/Recall 1.0/Applications/Recall.app", "/Volumes/Recall 1.0/Other.app",
            "/Applications/AppTranslocation/Test/d/Recall.app",
        ] {
            #expect(location(path) == nil)
        }
    }

    @Test func aTranslocatedCopyDoesNotPresumeAMountedDisk() {
        for root in ["/private/var/folders", "/var/folders"] {
            let path = root + "/x/y/T/AppTranslocation/example/d/Recall.app"
            #expect(location(path, readOnly: false, link: nil) == .translocated)
        }
        #expect(!DownloadLaunch.translocated.directions.contains("eject"))
    }

    @Test func requiresTheStandardAppAndExcludesVerificationAndAttendedBuilds() {
        let verification = ["RecallVerificationOnly", "RecallVerificationRevision"]
        for path in [
            "/Volumes/Recall 1.0/Recall.app", "/var/folders/x/T/AppTranslocation/y/d/Recall.app",
        ] {
            #expect(location(path, info: [:]) == nil)
            for key in ["CFBundleIdentifier", "CFBundleExecutable"] {
                var info = Self.preview
                info[key] = "other"
                #expect(location(path, info: info) == nil)
            }
            for key in verification + UpdateAvailability.attendedKeys {
                var info = Self.preview
                info[key] = true
                #expect(location(path, info: info) == nil)
            }
        }
    }
}

struct UpdateConsentTests {
    @Test func readsSparkleAnswerAsConsent() {
        #expect(UpdateConsent(answer: nil, downloads: true) == .undecided)
        #expect(UpdateConsent(answer: false, downloads: true) == .off)
        #expect(UpdateConsent(answer: true, downloads: false) == .notify)
        #expect(UpdateConsent(answer: true, downloads: true) == .automatic)
    }

    @Test func everyChoiceRoundTripsThroughSparkleSettings() {
        for choice in [UpdateConsent.off, .notify, .automatic] {
            let read = UpdateConsent(
                answer: choice.checksAutomatically,
                downloads: choice.downloadsAutomatically
            )
            #expect(read == choice)
        }
    }
}

struct UpdateAvailabilityTests {
    @Test func acceptsOnlyASignedHTTPSFeedWithAPinnedKey() {
        #expect(UpdaterFixture.check { _ in } == .ready(feed: UpdaterFixture.feed))
        #expect(UpdaterFixture.check { $0 = [:] } == .unavailable(.notConfigured))
        let unsafe: [(inout [String: Any]) -> Void] = [
            { $0["SUFeedURL"] = "http://updates.example.com/appcast.xml" },
            { $0["SUFeedURL"] = "https://user:secret@updates.example.com/appcast.xml" },
            { $0["SUFeedURL"] = nil },
            { $0["SUPublicEDKey"] = nil },
            { $0["SUPublicEDKey"] = Data(count: 32).base64EncodedString() },
            { $0["SUPublicEDKey"] = Data(count: 31).base64EncodedString() },
            { $0["SURequireSignedFeed"] = nil },
            { $0["SUSignedFeedFailureExpirationInterval"] = nil },
            { $0["SUSignedFeedFailureExpirationInterval"] = 1 },
            { $0["SUSignedFeedFailureExpirationInterval"] = false },
            { $0["SUVerifyUpdateBeforeExtraction"] = false },
            { $0["SUEnableAutomaticChecks"] = true },
            { $0["SUEnableAutomaticChecks"] = nil },
            { $0["SUEnableAutomaticChecks"] = "NO" },
            { $0["SUAutomaticallyUpdate"] = nil },
            { $0["SUAutomaticallyUpdate"] = 0 },
            { $0["SUEnableJavaScript"] = "YES" },
            { $0["SUAutomaticallyUpdate"] = true },
            { $0["SUEnableJavaScript"] = true },
        ]
        for change in unsafe {
            #expect(UpdaterFixture.check(change) == .unavailable(.unsafeConfiguration))
        }
    }

    @Test func leavesVerificationAndAttendedBuildsToTheirOwnPaths() {
        #expect(
            UpdaterFixture.check { $0["RecallVerificationOnly"] = true }
                == .unavailable(.verificationBuild)
        )
        #expect(
            UpdaterFixture.check({ _ in }, verificationLaunch: true)
                == .unavailable(.verificationBuild)
        )
        #expect(
            UpdaterFixture.check({ _ in }, environment: ["RECALL_TEST_HOOKS": "1"])
                == .unavailable(.testRun)
        )
        #expect(
            UpdaterFixture.check({ _ in }, environment: ["RECALL_TEST_HOOKS": "0"])
                == .ready(feed: UpdaterFixture.feed)
        )
        for key in UpdateAvailability.attendedKeys {
            #expect(UpdaterFixture.check { $0[key] = "x" } == .unavailable(.attendedChannel))
        }
    }

    @Test func refusesBundlesSparkleCannotReplace() {
        let binary = URL(fileURLWithPath: "/tmp/build/release")
        #expect(UpdaterFixture.check({ _ in }, bundle: binary) == .unavailable(.notAnApp))
        let moved = URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/Recall.app")
        #expect(UpdaterFixture.check({ _ in }, bundle: moved) == .unavailable(.translocated))
    }
}

@MainActor
struct UpdateWaitTests {
    @Test func noRestartUntilClientRequestsHaveStayedIdle() {
        var window = UpdateClientWindow()
        let start = ContinuousClock.now
        let steps: [(busy: Bool, offset: Int, ready: Bool)] = [
            (false, 0, false), (false, 349, false), (false, 350, true),
            (true, 1000, false), (false, 2000, false), (true, 2250, false),
            (false, 3000, false), (false, 4000, true), (false, 0, false),
        ]
        for step in steps {
            let ready = window.ready(busy: step.busy, at: start + .milliseconds(step.offset))
            #expect(ready == step.ready)
        }
    }

    @Test func holdsComeFirstThenAppStateThenTheUser() {
        #expect(
            UpdateWait.decide(
                requested: true,
                holds: [.clientRequest],
                app: .inCall,
                idle: 999,
                interacting: false
            ) == .held(.clientRequest)
        )
        #expect(
            UpdateWait.decide(requested: true, holds: [], app: .inCall, idle: 0, interacting: true)
                == .inCall
        )
        #expect(
            UpdateWait.decide(requested: true, holds: [], app: nil, idle: 0, interacting: true)
                == nil
        )
        #expect(
            UpdateWait.decide(requested: false, holds: [], app: nil, idle: 89, interacting: false)
                == .userActive
        )
        #expect(
            UpdateWait.decide(requested: false, holds: [], app: nil, idle: 90, interacting: true)
                == .userActive
        )
        #expect(
            UpdateWait.decide(requested: false, holds: [], app: nil, idle: 90, interacting: false)
                == nil
        )
    }

    @Test func failedStartupAllowsOnlyAnExplicitRestart() {
        #expect(
            UpdateWait.decide(
                requested: false,
                holds: [],
                app: .startupFailed,
                idle: 999,
                interacting: false
            ) == .startupFailed
        )
        #expect(
            UpdateWait.decide(
                requested: true,
                holds: [],
                app: .startupFailed,
                idle: 0,
                interacting: true
            ) == nil
        )
        #expect(
            UpdateWait.decide(requested: true, holds: [], app: .busy, idle: 0, interacting: true)
                == .busy
        )
        #expect(
            UpdateWait.decide(
                requested: true,
                holds: [.recording],
                app: .startupFailed,
                idle: 0,
                interacting: true
            ) == .held(.recording)
        )
        #expect(
            UpdateWait.decide(requested: true, holds: [], app: .locked, idle: 0, interacting: true)
                == .locked
        )
    }

    @Test func eachHoldEndsOnlyItsOwnClaim() {
        let holds = UpdateHolds()
        let first = holds.take(.clientRequest)
        let second = holds.take(.clientRequest)
        let window = holds.take(.userInteraction)
        #expect(holds.active == [.clientRequest, .userInteraction])
        first.release()
        first.release()
        #expect(!first.isHeld)
        #expect(holds.active == [.clientRequest, .userInteraction])
        second.release()
        window.release()
        #expect(holds.active.isEmpty)
    }
}

@MainActor
struct AppUpdaterTests {
    @Test func unavailableBuildsNeverCreateTheEngine() {
        let rig = Rig()
        let updater = rig.make(.unavailable(.verificationBuild))
        rig.mayStart = true
        updater.tick()
        updater.setConsent(.automatic)
        updater.checkForUpdates()
        #expect(rig.made == 0)
        #expect(!updater.isStarted)
        #expect(updater.consent == .undecided)
        #expect(!rig.engine.automaticallyChecksForUpdates)
    }

    @Test func undecidedNeverStartsOrAnswersForTheUser() {
        let rig = Rig()
        let updater = rig.make()
        rig.mayStart = true
        updater.tick()
        updater.tick()
        #expect(rig.engine.starts == 0)
        #expect(updater.consent == .undecided)
        #expect(rig.engine.answer == nil)
        #expect(!rig.engine.automaticallyDownloadsUpdates)
        #expect(!rig.engine.changedBeforeStart)
        #expect(!updater.canCheckForUpdates)
        #expect(updater.mayCheck)
    }

    @Test func aSavedChoiceStartsOnceSetupAllowsIt() {
        let rig = Rig()
        rig.engine.answer = true
        let updater = rig.make()
        #expect(updater.consent == .notify)
        updater.tick()
        #expect(rig.engine.starts == 0)
        rig.mayStart = true
        updater.tick()
        updater.tick()
        #expect(rig.engine.starts == 1)
        #expect(updater.canCheckForUpdates)
        #expect(updater.mayCheck)
        #expect(!rig.engine.changedBeforeStart)
    }

    @Test func consentChoicesMapToSparkleSettings() {
        let rig = Rig()
        let updater = rig.make()
        updater.setConsent(.automatic)
        #expect(updater.consent == .automatic)
        #expect(rig.engine.automaticallyChecksForUpdates)
        #expect(rig.engine.automaticallyDownloadsUpdates)
        #expect(rig.engine.starts == 1)
        updater.setConsent(.notify)
        #expect(updater.consent == .notify)
        #expect(!rig.engine.automaticallyDownloadsUpdates)
        updater.setConsent(.undecided)
        #expect(updater.consent == .notify)
        updater.setConsent(.off)
        #expect(updater.consent == .off)
        #expect(!rig.engine.automaticallyChecksForUpdates)
        #expect(!rig.engine.changedBeforeStart)
    }

    @Test func manualCheckWorksBeforeSetupFinishes() {
        let rig = Rig()
        let updater = rig.make()
        rig.engine.canCheckForUpdates = false
        updater.checkForUpdates()
        #expect(rig.engine.starts == 1)
        #expect(rig.engine.checks == 1)
        updater.checkForUpdates()
        #expect(rig.engine.checks == 1)
        rig.engine.canCheckForUpdates = true
        updater.checkForUpdates()
        #expect(rig.engine.checks == 2)
        #expect(updater.consent == .undecided)
    }

    @Test func failedStartTurnsUpdatesOffForThisLaunch() {
        let rig = Rig()
        let updater = rig.make()
        rig.engine.failsToStart = true
        updater.checkForUpdates()
        #expect(updater.availability == .unavailable(.failedToStart))
        #expect(!updater.canCheckForUpdates)
        rig.engine.failsToStart = false
        updater.checkForUpdates()
        updater.setConsent(.automatic)
        #expect(rig.engine.starts == 0)
        #expect(rig.engine.checks == 0)
    }

    @Test func automaticInstallWaitsForAQuietSafeMoment() {
        let rig = Rig()
        let updater = rig.make()
        updater.setConsent(.automatic)
        rig.download(updater)
        #expect(updater.pendingVersion == "2.0")
        #expect(rig.installs == 0)

        updater.tick()
        #expect(updater.waitingFor == .userActive)
        rig.idle = UpdateWait.quietInput
        rig.interacting = true
        updater.tick()
        #expect(updater.waitingFor == .userActive)
        rig.interacting = false
        rig.wait = .inCall
        updater.tick()
        #expect(updater.waitingFor == .inCall)
        rig.wait = nil
        let hold = updater.hold(.clientRequest)
        updater.tick()
        #expect(updater.waitingFor == .held(.clientRequest))
        #expect(rig.installs == 0)

        hold.release()
        updater.tick()
        #expect(updater.waitingFor == nil)
        #expect(rig.installs == 1)
        rig.now += 30
        updater.tick()
        #expect(rig.installs == 1)
        rig.now += 31
        updater.tick()
        #expect(rig.installs == 2)
    }

    @Test func restartToUpdateSkipsTheIdleWaitButNotSafety() {
        let rig = Rig()
        let updater = rig.make()
        updater.setConsent(.automatic)
        updater.installPendingNow()
        rig.download(updater)
        rig.wait = .backupRemoval
        rig.interacting = true
        updater.installPendingNow()
        #expect(rig.installs == 0)
        #expect(updater.waitingFor == .backupRemoval)
        rig.wait = nil
        updater.tick()
        #expect(rig.installs == 1)
    }

    @Test func turningAutomaticOffHoldsThePendingRestartForTheUser() {
        let rig = Rig()
        let updater = rig.make()
        updater.setConsent(.automatic)
        rig.download(updater)
        updater.setConsent(.notify)
        #expect(updater.waitingFor == .restartChoice)
        rig.idle = UpdateWait.quietInput
        updater.tick()
        rig.now += 120
        updater.tick()
        #expect(rig.installs == 0)
        #expect(updater.waitingFor == .restartChoice)
        #expect(updater.pendingVersion == "2.0")

        updater.setConsent(.off)
        updater.tick()
        #expect(rig.installs == 0)

        updater.installPendingNow()
        #expect(rig.installs == 1)
    }

    @Test func failedStartupNeverRestartsUnattended() {
        let rig = Rig()
        let updater = rig.make()
        updater.setConsent(.automatic)
        rig.download(updater)
        rig.wait = .startupFailed
        rig.idle = 999
        updater.tick()
        rig.now += 120
        updater.tick()
        #expect(rig.installs == 0)
        #expect(updater.waitingFor == .startupFailed)

        updater.installPendingNow()
        #expect(rig.installs == 1)
    }

    @Test func stillOpeningWaitsEvenWhenAsked() {
        let rig = Rig()
        let updater = rig.make()
        updater.setConsent(.automatic)
        rig.download(updater)
        rig.wait = .busy
        updater.installPendingNow()
        #expect(rig.installs == 0)
        #expect(updater.waitingFor == .busy)
    }

    @Test func aRestartRechecksForNewWorkBeforeContinuing() {
        let rig = Rig()
        let updater = rig.make()
        rig.wait = .checkingClients
        let postponed = updater.postponeRelaunch(version: "2.1") { rig.relaunches += 1 }
        #expect(postponed)
        #expect(updater.waitingFor == .checkingClients)
        rig.wait = .held(.clientRequest)
        updater.tick()
        #expect(rig.relaunches == 0)
        #expect(updater.waitingFor == .held(.clientRequest))
        rig.wait = nil
        updater.tick()
        updater.tick()
        #expect(rig.relaunches == 1)
    }

    @Test func postponedInstallAndRelaunchShowsWhatItWaitsFor() {
        let rig = Rig()
        let updater = rig.make()
        rig.wait = .inCall
        let postponed = updater.postponeRelaunch(version: "2.1") { rig.relaunches += 1 }
        #expect(postponed)
        #expect(updater.pendingVersion == "2.1")
        #expect(updater.waitingFor == .inCall)
        let shown = AppUpdateMenuState(updater, info: [:])
        #expect(shown.hasRestart)
        #expect(shown.waitLine == UpdateWait.inCall.explanation)
        rig.wait = nil
        updater.tick()
        #expect(rig.relaunches == 1)
        #expect(updater.waitingFor == nil)
    }

    @Test func relaunchIsPostponedOnlyWhileUnsafe() {
        let rig = Rig()
        let updater = rig.make()
        rig.interacting = true
        let safe = updater.postponeRelaunch(version: "2.0") { rig.relaunches += 1 }
        #expect(!safe)
        let hold = updater.hold(.recording)
        let postponed = updater.postponeRelaunch(version: "2.0") { rig.relaunches += 1 }
        #expect(postponed)
        #expect(updater.waitingFor == .held(.recording))
        updater.tick()
        #expect(rig.relaunches == 0)
        hold.release()
        updater.tick()
        #expect(rig.relaunches == 1)
        #expect(updater.waitingFor == nil)
        updater.tick()
        #expect(rig.relaunches == 1)
    }

    @Test func gentleOffersShowOnlyWhenSparkleDoesNotShowThem() {
        let rig = Rig()
        let updater = rig.make()
        updater.offered(version: "2.0", shownBySparkle: true)
        #expect(updater.offeredVersion == nil)
        updater.offered(version: "2.0", shownBySparkle: false)
        #expect(updater.offeredVersion == "2.0")
        updater.attended()
        #expect(updater.offeredVersion == nil)
    }
}
