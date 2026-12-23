import Foundation
import RecallKit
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
    var begins = 0
    var cancels = 0
    var acceptsUpdateNow = true
    var live = false
    private var begun = false

    var holdsUpdateNowSession: Bool { live }

    func start() throws {
        if failsToStart { throw StartFailure() }
        starts += 1
    }

    func checkForUpdates() {
        checks += 1
    }

    func beginUpdateNow() -> Bool {
        begins += 1
        guard acceptsUpdateNow, !live else { return false }
        begun = true
        return true
    }

    func cancelUpdateNow() {
        cancels += 1
        if begun { live = true }
        begun = false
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
    var signing = SignedUpdateIdentity.Status.eligible(team: "TEST")
    var freeBytes: Int64? = 8 * 1024 * 1024 * 1024
    var library: UpdateLibraryProof? = UpdateLibraryProof(schema: 12, history: true)
    var libraryUnavailable = false
    var cutoffs: [Date] = []
    var scheduled: [(at: Date, work: @MainActor @Sendable () -> Void)] = []
    var lines: [String] = []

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
        updater.verifySigning = { done in done(self.signing) }
        updater.freeBytes = { self.freeBytes }
        updater.measureLibrary = { cutoff, done in
            self.cutoffs.append(cutoff)
            done(self.libraryUnavailable ? nil : self.library)
        }
        updater.libraryUnavailable = { self.libraryUnavailable }
        updater.after = { delay, work in self.scheduled.append((self.now + delay, work)) }
        updater.log = { self.lines.append($0) }
        return updater
    }

    func advance(_ seconds: TimeInterval) {
        now += seconds
        let due = scheduled.filter { $0.at <= now }
        scheduled.removeAll { $0.at <= now }
        for item in due { item.work() }
    }

    func close(_ updater: AppUpdater) {
        engine.live = false
        updater.updateNowSessionClosed()
    }

    func download(_ updater: AppUpdater, version: String = "2.0") {
        let accepted = updater.installReady(version: version, install: { self.installs += 1 })
        #expect(accepted)
    }
}

private func request(
    _ action: UpdateNowRequest.Action,
    session: UUID? = nil,
    at date: Date = Date(timeIntervalSince1970: 1_800_000_000)
) -> UpdateNowRequest {
    UpdateNowRequest(action: action, requestedAt: date, launchID: UUID(), session: session)
}

@MainActor
private func answer(_ updater: AppUpdater, _ sent: UpdateNowRequest) -> AppUpdateReport.Answer? {
    updater.answers.last { $0.request == sent.id }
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

    @Test func anUpdateHeldByALockedMacGoesOnAfterTheUnlock() {
        for automatic in [true, false] {
            let rig = Rig()
            rig.mayStart = true
            rig.idle = 1_000
            let updater = rig.make()
            if automatic {
                updater.setConsent(.automatic)
            } else {
                updater.updateNow(from: .menu)
                let offer = UpdateOffer(
                    version: "2.0",
                    bytes: 1,
                    downloaded: false,
                    informationOnly: false,
                    majorUpgrade: false
                )
                #expect(updater.updateNowFound(offer) == .install)
            }
            rig.wait = .locked
            if automatic {
                rig.download(updater)
            } else {
                #expect(
                    updater.postponeRelaunch(version: "2.0", relaunch: { rig.relaunches += 1 })
                )
            }
            for _ in 0..<720 {
                rig.advance(5)
                updater.tick()
            }
            #expect(rig.installs + rig.relaunches == 0)
            #expect(updater.waitingFor == .locked)

            rig.wait = nil
            for _ in 0..<4 {
                updater.tick()
                rig.advance(5)
            }
            #expect(rig.installs + rig.relaunches == 1)
        }
    }

    @Test func nothingInstallsUntilThisVersionCanComeBack() {
        let rig = Rig()
        rig.mayStart = true
        rig.idle = 1_000
        let updater = rig.make()
        var watched = 0
        updater.watchRelaunch = { watched += 1 }
        updater.wayBack = { .noWayBack }
        updater.setConsent(.automatic)
        rig.download(updater)
        updater.tick()
        #expect(rig.installs == 0)
        #expect(updater.waitingFor == .noWayBack)
        #expect(updater.postponeRelaunch(version: "2.0", relaunch: { rig.relaunches += 1 }))
        updater.tick()
        #expect(rig.relaunches == 0)

        updater.wayBack = { nil }
        updater.tick()
        #expect(rig.relaunches == 1)
        #expect(watched == 0)
        updater.relaunching()
        #expect(watched == 1)
    }

    @Test func anUpdateThatFellThroughEndsItsWatchOnce() {
        let rig = Rig()
        let updater = rig.make()
        var ended = 0
        updater.endWatch = { ended += 1 }
        updater.relaunchFailed()
        updater.updateNowFailed("Stopped.")
        #expect(ended == 0)

        updater.relaunching()
        updater.updateNowFailed("The update didn’t finish installing.")
        #expect(ended == 1)
        updater.relaunchFailed()
        #expect(ended == 1)

        updater.relaunching()
        updater.relaunchFailed()
        #expect(ended == 2)
    }

    @Test func anUpdateThatFallsThroughDuringTheQuitKeepsItsWatch() {
        let updater = Rig().make()
        var ended = 0
        updater.endWatch = { ended += 1 }
        updater.relaunching()
        updater.isQuitting = true
        updater.updateNowFailed("The update didn’t finish installing.")
        #expect(ended == 0)

        updater.isQuitting = false
        #expect(ended == 1)
        updater.isQuitting = true
        updater.isQuitting = false
        #expect(ended == 1)
    }

    @Test func theCopyIsSavedOnlyWhenNothingElseHoldsTheUpdate() {
        let rig = Rig()
        rig.mayStart = true
        rig.idle = 1_000
        let updater = rig.make()
        var saves = 0
        updater.wayBack = {
            saves += 1
            return .savingWayBack
        }
        updater.setConsent(.automatic)
        rig.wait = .onCall
        rig.download(updater)
        updater.tick()
        #expect(updater.waitingFor == .onCall)
        #expect(saves == 0)

        rig.wait = nil
        rig.idle = 0
        updater.tick()
        #expect(updater.waitingFor == .userActive)
        #expect(saves == 0)

        rig.idle = 1_000
        updater.tick()
        #expect(updater.waitingFor == .savingWayBack)
        #expect(saves > 0)
        #expect(rig.installs == 0)
    }

    @Test func aVersionThatFailedIsExplainedAndNotInstalledByItselfAgain() {
        let rig = Rig()
        let updater = rig.make()
        let result = UpdateWayBack.Result(
            outcome: .wentBack,
            failed: "2.0",
            version: "1.0",
            at: rig.now
        )
        updater.returned(result)
        let menu = AppUpdateMenuState(updater)
        #expect(menu.menuLines(at: rig.now + 3_600) == [result.line])
        #expect(menu.menuLines(at: rig.now + 90_000) != [result.line])
        #expect(updater.refusesInBackground(version: "2.0"))
        #expect(!updater.refusesInBackground(version: "2.1"))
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

    @Test(arguments: [true, false, nil])
    func aRestartWaitsUntilTheLastWordsOfACallAreSettled(saved: Bool?) async throws {
        var instant = ContinuousClock.now
        let teams = MeetingEndpoint(app: .teams, pid: 12)
        var reports: [@Sendable (Bool) -> Void] = []
        let meetings = MeetingController(
            preferences: [.teams: .always],
            eligible: { true },
            save: { _, _ in },
            renew: { _, _ in true },
            endAudio: {},
            finishAudio: { report in
                reports.append(report)
                return {}
            },
            clock: { instant },
            schedulesChecks: false
        )
        func see(_ signal: MeetingSignal) throws {
            meetings.complete(try #require(meetings.beginCheck()), signal: signal)
        }
        let rig = Rig()
        let updater = rig.make()
        updater.appWait = {
            meetings.updateWait(
                callMode: false,
                onCall: false,
                backupRemoval: false,
                libraryOpen: true,
                libraryFailed: false,
                workIdle: true
            )
        }
        updater.setConsent(.automatic)
        rig.idle = UpdateWait.quietInput
        try see(.confirmed(teams))
        try see(.confirmed(teams))
        rig.download(updater)
        updater.tick()
        #expect(updater.waitingFor == .inCall)

        try see(.none)
        #expect(!meetings.status.inCall)
        try #require(reports.count == 1)
        updater.tick()
        #expect(updater.waitingFor == .held(.recording))
        #expect(updater.currentWait(requested: true) == .held(.recording))
        #expect(rig.installs == 0)

        if let saved {
            reports[0](saved)
        } else {
            instant += MeetingController.updateWaitsForSaving - .seconds(1)
            updater.tick()
            #expect(rig.installs == 0)
            instant += .seconds(1)
        }
        for _ in 0..<200 where meetings.savingCallEnd {
            try await Task.sleep(for: .milliseconds(10))
        }
        updater.tick()
        #expect(updater.waitingFor == nil)
        #expect(rig.installs == 1)
    }

    @Test func updateNowSkipsTheIdleWaitButNotSafety() {
        let rig = Rig()
        let updater = rig.make()
        updater.setConsent(.automatic)
        rig.download(updater)
        rig.wait = .backupRemoval
        rig.interacting = true
        updater.updateNow(from: .menu)
        #expect(rig.engine.begins == 0)
        #expect(rig.installs == 0)
        #expect(updater.waitingFor == .backupRemoval)
        #expect(updater.nowStep == .waiting("2.0"))
        rig.wait = nil
        updater.tick()
        #expect(updater.nowStep == .restarting("2.0"))
        #expect(rig.installs == 0)
        rig.advance(AppUpdater.restartNotice)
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

        updater.updateNow(from: .menu)
        #expect(rig.installs == 0)
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.installs == 1)
    }

    @Test func failedStartupNeverInstallsAndPointsToTheLibrarySteps() {
        let rig = Rig()
        let updater = rig.make()
        updater.setConsent(.automatic)
        rig.download(updater)
        rig.wait = .startupFailed
        rig.libraryUnavailable = true
        rig.idle = 999
        updater.tick()
        rig.now += 120
        updater.tick()
        #expect(rig.installs == 0)
        #expect(updater.waitingFor == .startupFailed)
        let shown = AppUpdateMenuState(updater, info: [:])
        #expect(shown.nowButtons(reachable: true).isEmpty)
        #expect(shown.statusLine == "Recall 2.0 is downloaded.")
        #expect(shown.menuLines(at: rig.now).first == "Recall 2.0 is downloaded.")
        #expect(shown.waitLine?.contains("Follow Recall’s steps for the library first.") == true)
        #expect(shown.waitLine?.contains("may install when Recall quits") == true)
        #expect(shown.waitLine?.contains("open it again") == false)
        #expect(shown.waitLine?.contains("Update Now") == false)

        updater.updateNow(from: .menu)
        let sent = request(.start, session: updater.nowSession)
        updater.handle(sent)
        rig.advance(AppUpdater.restartNotice)
        rig.advance(AppUpdater.restartWatch)
        updater.tick()
        #expect(rig.installs == 0)
        #expect(rig.engine.begins == 0)
        #expect(updater.nowStep == nil)
        #expect(updater.nowResult == .libraryFailed(installsOnQuit: "2.0"))
        #expect(answer(updater, sent)?.outcome == .started)
        let report = AppUpdateMenuState(updater, info: [:]).report(at: rig.now)
        #expect(report.phase == .stopped)
        #expect(report.line.contains("Follow Recall’s steps for the library first."))
        #expect(report.line.contains("may install when Recall quits"))
        #expect(updater.consent == .automatic)

        updater.setConsent(.notify)
        updater.tick()
        #expect(updater.waitingFor == .restartChoice)
        var state = MenuState()
        state.openFailure = MenuState.databaseChanged
        state.appUpdate = AppUpdateMenuState(updater, info: [:])
        let view = state.updateView
        #expect(view?.nowButtons(reachable: true).isEmpty == true)
        #expect(view?.waitLine == UpdateWait.startupFailed.explanation)
        let titles = MenuModel.entries(for: state).compactMap { entry -> String? in
            if case .button(let button) = entry { button.title } else { nil }
        }
        #expect(!titles.contains("Update Now"))

        rig.wait = nil
        rig.libraryUnavailable = false
        updater.updateNow(from: .menu)
        #expect(updater.nowStep == .restarting("2.0"))
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.installs == 1)
    }

    @Test func failedStartupWithNothingDownloadedPointsToTheLibrarySteps() {
        let rig = Rig()
        rig.wait = .startupFailed
        rig.libraryUnavailable = true
        let updater = rig.make()
        updater.updateNow(from: .menu)
        #expect(rig.engine.begins == 0)
        #expect(updater.nowResult == .libraryFailed(installsOnQuit: nil))
        #expect(
            updater.nowResult?.line.contains("Follow Recall’s steps for the library first.") == true
        )
        rig.wait = .busy
        rig.libraryUnavailable = false
        rig.library = nil
        updater.updateNow(from: .menu)
        #expect(updater.nowResult == .libraryUnready)
    }

    @Test func stillOpeningWaitsEvenWhenAsked() {
        let rig = Rig()
        let updater = rig.make()
        updater.setConsent(.automatic)
        rig.download(updater)
        rig.wait = .busy
        updater.updateNow(from: .menu)
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.installs == 0)
        #expect(updater.waitingFor == .busy)
        #expect(updater.nowStep == .waiting("2.0"))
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

@MainActor
struct UpdateNowTests {
    private func offer(
        _ version: String = "2.1",
        bytes: UInt64 = 120_000_000,
        downloaded: Bool = false,
        informationOnly: Bool = false,
        majorUpgrade: Bool = false,
        installing: Bool = false
    ) -> UpdateOffer {
        UpdateOffer(
            version: version,
            bytes: bytes,
            downloaded: downloaded || installing,
            informationOnly: informationOnly,
            majorUpgrade: majorUpgrade,
            installing: installing
        )
    }

    private func staged(_ rig: Rig, _ updater: AppUpdater, version: String = "2.1") {
        updater.updateNow(from: .menu)
        #expect(updater.updateNowFound(offer(version)) == .install)
        let postponed = updater.postponeRelaunch(version: version) { rig.relaunches += 1 }
        #expect(postponed)
    }

    @Test func oneActionChecksDownloadsShowsANoticeThenRestarts() {
        let rig = Rig()
        let updater = rig.make()

        updater.updateNow(from: .menu)
        #expect(rig.engine.starts == 1)
        #expect(rig.engine.begins == 1)
        #expect(updater.nowStep == .checking)
        #expect(AppUpdateMenuState(updater, info: [:]).activityLabel == "Updating")
        #expect(updater.updateNowFound(offer()) == .install)
        #expect(updater.nowStep == .downloading("2.1"))

        let postponed = updater.postponeRelaunch(version: "2.1") { rig.relaunches += 1 }
        #expect(postponed)
        #expect(updater.nowStep == .restarting("2.1"))
        #expect(AppUpdateMenuState(updater, info: [:]).activityLabel == "Restarting")
        rig.advance(AppUpdater.restartNotice - 1)
        updater.tick()
        #expect(rig.relaunches == 0)
        rig.advance(1)
        #expect(rig.relaunches == 1)

        #expect(updater.consent == .undecided)
        #expect(rig.engine.answer == nil)
        #expect(!rig.engine.automaticallyChecksForUpdates)
        #expect(!rig.engine.automaticallyDownloadsUpdates)
        #expect(rig.engine.checks == 0)
    }

    @Test func cancelBeforeTheRelaunchKeepsTheUpdateForQuit() {
        let rig = Rig()
        let updater = rig.make()
        staged(rig, updater)
        #expect(updater.nowStep == .restarting("2.1"))

        updater.cancelUpdateNow()
        #expect(rig.engine.cancels == 1)
        #expect(updater.nowStep == nil)
        #expect(updater.nowResult == .canceled(installsOnQuit: "2.1"))
        #expect(updater.waitingFor == .restartChoice)
        rig.advance(AppUpdater.restartNotice)
        rig.idle = 999
        rig.advance(AppUpdater.retryGap)
        updater.tick()
        #expect(rig.relaunches == 0)

        updater.checkForUpdates()
        #expect(rig.engine.checks == 1)
        updater.tick()
        rig.advance(AppUpdater.restartNotice)
        rig.advance(AppUpdater.restartWatch)
        updater.tick()
        #expect(rig.relaunches == 0)
        #expect(updater.waitingFor == .restartChoice)
        #expect(updater.nowStep == nil)

        updater.updateNow(from: .menu)
        #expect(rig.engine.begins == 1)
        #expect(updater.nowStep == .restarting("2.1"))
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.relaunches == 1)
    }

    @Test func lateRepliesAfterCancelNeverInstall() {
        let rig = Rig()
        let updater = rig.make()
        updater.updateNow(from: .menu)
        updater.cancelUpdateNow()
        #expect(rig.engine.cancels == 1)
        #expect(updater.nowResult == .canceled(installsOnQuit: nil))

        #expect(updater.updateNowFound(offer()) == .decline)
        updater.updateNowEnded(.upToDate)
        #expect(updater.nowResult == .canceled(installsOnQuit: nil))
        let postponed = updater.postponeRelaunch(version: "2.1") { rig.relaunches += 1 }
        #expect(postponed)
        rig.advance(AppUpdater.restartNotice)
        rig.advance(AppUpdater.retryGap)
        updater.tick()
        #expect(rig.relaunches == 0)
        #expect(updater.waitingFor == .restartChoice)
    }

    @Test func aSigningCheckThatFinishesAfterCancelIsIgnored() {
        let rig = Rig()
        let updater = rig.make()
        var finish: (@MainActor @Sendable (SignedUpdateIdentity.Status) -> Void)?
        updater.verifySigning = { finish = $0 }
        updater.updateNow(from: .menu)
        #expect(updater.nowStep == .checking)
        updater.cancelUpdateNow()
        finish?(.eligible(team: "TEST"))
        #expect(rig.engine.begins == 0)
        #expect(updater.nowStep == nil)
    }

    @Test func aDownloadThatLandsDuringTheSigningCheckStillGetsTheNotice() {
        let rig = Rig()
        let updater = rig.make()
        updater.setConsent(.automatic)
        rig.idle = UpdateWait.quietInput
        var finish: (@MainActor @Sendable (SignedUpdateIdentity.Status) -> Void)?
        updater.verifySigning = { finish = $0 }
        updater.updateNow(from: .menu)
        rig.download(updater)
        updater.tick()
        #expect(rig.installs == 0)

        finish?(.eligible(team: "TEST"))
        #expect(rig.engine.begins == 0)
        #expect(updater.nowStep == .restarting("2.0"))
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.installs == 1)
    }

    @Test func holdsCallsAndLocksStillComeFirstAndResetTheNotice() {
        let rig = Rig()
        let updater = rig.make()
        let write = updater.hold(.recording)
        staged(rig, updater)
        #expect(updater.nowStep == .waiting("2.1"))
        #expect(updater.waitingFor == .held(.recording))
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.relaunches == 0)

        write.release()
        updater.tick()
        #expect(updater.nowStep == .restarting("2.1"))
        rig.advance(AppUpdater.restartNotice - 2)
        rig.wait = .inCall
        updater.tick()
        #expect(updater.nowStep == .waiting("2.1"))
        rig.advance(2)
        #expect(rig.relaunches == 0)

        rig.wait = .locked
        updater.tick()
        #expect(updater.waitingFor == .locked)
        rig.wait = .held(.clientRequest)
        updater.tick()
        rig.wait = nil
        updater.tick()
        #expect(updater.nowStep == .restarting("2.1"))
        rig.advance(AppUpdater.restartNotice - 1)
        updater.tick()
        #expect(rig.relaunches == 0)
        rig.advance(1)
        #expect(rig.relaunches == 1)
    }

    @Test func aCallRightAfterTheUnlockHoldsTheUpdateUntilItEnds() {
        let rig = Rig()
        let updater = rig.make()
        rig.wait = .locked
        staged(rig, updater)
        #expect(updater.waitingFor == .locked)

        rig.wait = nil
        updater.tick()
        #expect(updater.nowStep == .restarting("2.1"))
        rig.wait = .onCall
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.relaunches == 0)
        #expect(updater.nowStep == .waiting("2.1"))
        #expect(updater.waitingFor == .onCall)
        for _ in 0..<720 {
            rig.advance(5)
            updater.tick()
        }
        #expect(rig.relaunches == 0)

        rig.wait = nil
        updater.tick()
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.relaunches == 1)
    }

    @Test func aCommandRequestWaitsForABreakAndClosedWindows() {
        let rig = Rig()
        let updater = rig.make()
        updater.updateNow(from: .command)
        #expect(updater.updateNowFound(offer()) == .install)
        _ = updater.postponeRelaunch(version: "2.1") { rig.relaunches += 1 }
        #expect(updater.waitingFor == .userActive)
        #expect(updater.nowStep == .waiting("2.1"))
        rig.idle = UpdateWait.quietInput
        rig.interacting = true
        updater.tick()
        #expect(updater.waitingFor == .userActive)
        rig.interacting = false
        updater.tick()
        #expect(updater.nowStep == .restarting("2.1"))
        rig.idle = 0
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.relaunches == 0)
        #expect(updater.nowStep == .waiting("2.1"))

        let shown = AppUpdateMenuState(updater, info: [:])
        #expect(
            shown.nowButtons(reachable: true).map(\.action) == [.updateAppNow, .cancelAppUpdate]
        )
        updater.updateNow(from: .menu)
        #expect(updater.nowStep == .restarting("2.1"))
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.relaunches == 1)
    }

    @Test func anUnsignedCopyRefusesWithTheNextStep() {
        for status in [SignedUpdateIdentity.Status.notDeveloperID, .unverified] {
            let rig = Rig()
            rig.signing = status
            let updater = rig.make()
            updater.updateNow(from: .menu)
            #expect(rig.engine.starts == 0)
            #expect(rig.engine.begins == 0)
            #expect(updater.nowResult == .notSigned)
            #expect(!updater.mayUpdateNow)
            let shown = AppUpdateMenuState(updater, info: [:])
            #expect(shown.nowButtons(reachable: true).isEmpty)
            #expect(shown.report(at: rig.now).phase == .unavailable)
            #expect(shown.report(at: rig.now).line == UpdateNowResult.notSigned.line)
        }
    }

    @Test func unavailableBuildsTakeNoRequestsAndSayTheirNextStep() {
        let rig = Rig()
        let updater = rig.make(.unavailable(.notConfigured))
        let sent = request(.start)
        updater.handle(sent)
        #expect(rig.made == 0)
        #expect(updater.nowStep == nil)
        #expect(answer(updater, sent)?.outcome == .refused)
        let report = AppUpdateMenuState(updater, info: [:]).report(at: rig.now)
        #expect(report.phase == .unavailable)
        #expect(!report.takesRequests)
        #expect(report.line.contains(UpdateAvailability.Reason.notConfigured.explanation))
        #expect(
            report.line.contains(UpdateAvailability.Reason.notConfigured.nextStep ?? "missing")
        )
        #expect(answer(updater, sent)?.line == report.line)
    }

    @Test func lowSpaceAndIncompatibleOffersAreNotInstalled() {
        let rig = Rig()
        rig.freeBytes = 300 * 1024 * 1024
        let updater = rig.make()
        updater.updateNow(from: .menu)
        let needed = offer().neededBytes
        #expect(updater.updateNowFound(offer()) == .lowSpace(needed))
        #expect(updater.nowResult == .lowSpace("2.1", needed))
        #expect(updater.nowStep == nil)

        rig.freeBytes = needed
        updater.updateNow(from: .menu)
        #expect(updater.updateNowFound(offer()) == .install)
        updater.cancelUpdateNow()
        rig.close(updater)

        for incompatible in [offer(majorUpgrade: true), offer(informationOnly: true)] {
            updater.updateNow(from: .menu)
            #expect(updater.updateNowFound(incompatible) == .attend)
            #expect(updater.nowResult == .needsAttention("2.1"))
        }
        #expect(offer(downloaded: true).neededBytes == UpdateOffer.margin)
        #expect(offer(bytes: .max).neededBytes > 0)
        #expect(offer().decision(freeBytes: nil) == .unknownSpace)
        #expect(offer(downloaded: true).decision(freeBytes: nil) == .unknownSpace)
    }

    @Test func aDriveWithoutAnAnswerForImportantUseIsNotTakenAsFull() throws {
        let drive = URL(fileURLWithPath: "/System/Volumes/Preboot", isDirectory: true)
        let plain = try drive.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        try #require((plain.volumeAvailableCapacity ?? 0) > 0)

        let free = UpdateOffer.freeBytes(beside: drive.appendingPathComponent("Recall.app"))

        #expect((free ?? 0) > 0)
    }

    @Test func unknownFreeSpaceIsNeverTakenAsEnough() {
        let rig = Rig()
        rig.freeBytes = nil
        let updater = rig.make()
        updater.updateNow(from: .command)
        #expect(updater.updateNowFound(offer()) == .unknownSpace)
        #expect(updater.nowStep == nil)
        #expect(updater.nowResult == .spaceUnknown("2.1"))
        let report = AppUpdateMenuState(updater, info: [:]).report(at: rig.now)
        #expect(report.phase == .stopped)
        #expect(report.line.contains("couldn’t check the free space"))
        #expect(rig.relaunches == 0)
    }

    @Test func busyAndFailedSessionsSayWhyAndCanBeRetried() {
        let rig = Rig()
        let updater = rig.make()
        rig.engine.acceptsUpdateNow = false
        updater.updateNow(from: .menu)
        #expect(updater.nowResult == .busy)

        rig.engine.acceptsUpdateNow = true
        updater.updateNow(from: .menu)
        #expect(updater.nowStep == .checking)
        updater.updateNowEnded(.stopped("The network connection was lost."))
        #expect(updater.nowResult == .stopped("The network connection was lost."))

        updater.updateNow(from: .menu)
        updater.updateNowEnded(.upToDate)
        #expect(updater.nowResult == .upToDate)
        #expect(rig.engine.begins == 3)
    }

    @Test func eachUpdateKeepsOneSessionAcrossJoinsAndCancel() {
        let rig = Rig()
        let updater = rig.make()
        let started = request(.start)
        updater.handle(started)
        let session = updater.nowSession
        #expect(session != nil)
        #expect(answer(updater, started)?.outcome == .started)
        #expect(answer(updater, started)?.session == session)
        let joined = request(.join, session: session)
        updater.handle(joined)
        #expect(updater.nowSession == session)
        #expect(answer(updater, joined)?.outcome == .joined)
        let canceled = request(.cancel, session: session)
        updater.handle(canceled)
        #expect(answer(updater, canceled)?.outcome == .canceled)
        #expect(answer(updater, canceled)?.line == "Update canceled.")
        let report = AppUpdateMenuState(updater, info: [:]).report(at: rig.now)
        #expect(report.session == session)
        #expect(report.phase == .canceled)
        #expect(report.answer(to: canceled.id)?.outcome == .canceled)
        rig.close(updater)
        updater.updateNow(from: .menu)
        #expect(updater.nowSession != session)
        #expect(AppUpdateMenuState(updater, info: [:]).report(at: rig.now).session != session)
    }

    @Test func repeatedRequestsJoinTheRunningUpdate() {
        let rig = Rig()
        let updater = rig.make()
        updater.updateNow(from: .menu)
        let joined = request(.join, session: updater.nowSession)
        updater.handle(joined)
        updater.updateNow(from: .menu)
        #expect(rig.engine.begins == 1)
        #expect(answer(updater, joined)?.outcome == .joined)
        #expect(updater.nowOrigin == .menu)
    }

    @Test func commandRequestsActOnlyOnTheSessionTheyName() {
        let rig = Rig()
        let updater = rig.make()
        let first = request(.start)
        updater.handle(first)
        let running = updater.nowSession

        let second = request(.start)
        updater.handle(second)
        #expect(answer(updater, second)?.outcome == .refused)
        #expect(answer(updater, second)?.line == AppUpdater.changedLine)
        let stale = request(.start, session: running)
        updater.handle(stale)
        #expect(answer(updater, stale)?.outcome == .refused)
        #expect(rig.engine.begins == 1)

        let wrong = request(.join, session: UUID())
        updater.handle(wrong)
        #expect(answer(updater, wrong)?.outcome == .refused)
        let elsewhere = request(.cancel, session: UUID())
        updater.handle(elsewhere)
        #expect(answer(updater, elsewhere)?.outcome == .refused)
        #expect(updater.nowStep == .checking)
        #expect(rig.engine.cancels == 0)

        updater.cancelUpdateNow()
        let late = request(.join, session: running)
        updater.handle(late)
        #expect(answer(updater, late)?.outcome == .idle)
        #expect(answer(updater, late)?.line == "Update canceled.")
        let after = request(.cancel, session: running)
        updater.handle(after)
        #expect(answer(updater, after)?.outcome == .idle)
        #expect(answer(updater, after)?.line == "Update canceled.")
        let nothing = request(.cancel)
        updater.handle(nothing)
        #expect(answer(updater, nothing)?.outcome == .idle)
        #expect(answer(updater, nothing)?.line == "No update was in progress.")
        #expect(updater.nowStep == nil)

        let busy = request(.start, session: running)
        updater.handle(busy)
        #expect(answer(updater, busy)?.outcome == .started)
        #expect(updater.nowResult == .busy)
        rig.close(updater)
        let again = request(.start, session: updater.nowSession)
        updater.handle(again)
        #expect(answer(updater, again)?.outcome == .started)
        #expect(updater.nowStep == .checking)
        #expect(rig.engine.begins == 3)
    }

    @Test func aRestartThatNeverHappensIsReported() {
        let rig = Rig()
        let updater = rig.make()
        staged(rig, updater)
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.relaunches == 1)
        #expect(updater.nowStep == .handedOff("2.1"))
        rig.advance(AppUpdater.restartWatch)
        #expect(updater.nowResult == .notRestarted("2.1", canRetry: false))
        #expect(updater.nowResult?.line.contains("may install when you quit Recall") == true)
        #expect(updater.nowResult?.phase == .stopped)

        rig.advance(UpdateNowResult.shownFor)
        updater.updateNow(from: .menu)
        #expect(rig.engine.begins == 1)
        #expect(updater.nowStep == nil)
        #expect(updater.nowResult == .notRestarted("2.1", canRetry: false))
        #expect(updater.nowResultAt == rig.now)
    }

    @Test func aDelayedQuitCanBeRetriedOnlyWhenChosen() {
        let rig = Rig()
        let updater = rig.make()
        staged(rig, updater)
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.relaunches == 1)
        var retries = 0
        updater.updateNowCanRetry { retries += 1 }
        #expect(updater.nowStep == .handedOff("2.1"))
        rig.advance(AppUpdater.restartWatch)
        #expect(updater.nowResult == .notRestarted("2.1", canRetry: true))
        #expect(updater.nowResult?.line.contains("choose Update Now") == true)
        #expect(updater.waitingFor == .restartChoice)
        rig.idle = 999
        rig.advance(AppUpdater.restartNotice)
        updater.tick()
        #expect(retries == 0)

        updater.updateNow(from: .menu)
        #expect(rig.engine.begins == 1)
        #expect(updater.nowStep == .restarting("2.1"))
        rig.advance(AppUpdater.restartNotice)
        #expect(retries == 1)
        #expect(rig.relaunches == 1)
    }

    @Test func aRetryThatArrivesAfterTheWatchStillRecovers() {
        let rig = Rig()
        let updater = rig.make()
        staged(rig, updater)
        rig.advance(AppUpdater.restartNotice)
        rig.advance(AppUpdater.restartWatch)
        #expect(updater.nowResult == .notRestarted("2.1", canRetry: false))
        var retries = 0
        updater.updateNowCanRetry { retries += 1 }
        #expect(updater.nowResult == .notRestarted("2.1", canRetry: true))
        updater.tick()
        #expect(retries == 0)
        updater.updateNow(from: .command)
        rig.idle = UpdateWait.quietInput
        updater.tick()
        rig.advance(AppUpdater.restartNotice)
        #expect(retries == 1)
    }

    @Test func aStagedInstallThatAsksToPostponeAgainKeepsItsNoticeAndWatch() {
        let rig = Rig()
        let updater = rig.make()
        rig.download(updater, version: "2.1")
        updater.updateNow(from: .menu)
        #expect(rig.engine.begins == 0)
        #expect(updater.nowStep == .restarting("2.1"))
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.installs == 1)

        let postponed = updater.postponeRelaunch(version: "2.1") { rig.relaunches += 1 }
        #expect(!postponed)
        #expect(updater.nowStep == .handedOff("2.1"))
        #expect(AppUpdateMenuState(updater, info: [:]).activityLabel == "Restarting")
        rig.advance(AppUpdater.restartWatch)
        #expect(updater.nowResult == .notRestarted("2.1", canRetry: true))
        #expect(rig.relaunches == 0)
    }

    @Test func aFailureAfterTheUpdateIsStagedIsReportedAndNothingRestarts() {
        let rig = Rig()
        let updater = rig.make()
        staged(rig, updater)
        updater.updateNowFailed("The installer couldn’t finish.")
        #expect(updater.nowStep == nil)
        #expect(updater.nowResult == .stopped("The installer couldn’t finish."))
        #expect(updater.pendingVersion == nil)
        #expect(updater.waitingFor == nil)
        rig.idle = 999
        rig.advance(AppUpdater.restartNotice)
        rig.advance(AppUpdater.restartWatch)
        updater.tick()
        #expect(rig.relaunches == 0)

        staged(rig, updater)
        updater.cancelUpdateNow()
        #expect(updater.nowResult == .canceled(installsOnQuit: "2.1"))
        rig.engine.live = false
        updater.updateNowFailed("The installer couldn’t finish.")
        #expect(updater.nowResult == .stopped("The installer couldn’t finish."))
        updater.updateNow(from: .menu)
        #expect(rig.engine.begins == 3)
        #expect(updater.nowStep == .checking)
    }

    @Test func aCanceledUpdateThatStagesLateSaysItInstallsOnQuit() {
        let rig = Rig()
        let updater = rig.make()
        updater.updateNow(from: .menu)
        #expect(updater.updateNowFound(offer(downloaded: true)) == .install)
        updater.cancelUpdateNow()
        #expect(updater.nowResult == .canceled(installsOnQuit: nil))
        let postponed = updater.postponeRelaunch(version: "2.1") { rig.relaunches += 1 }
        #expect(postponed)
        #expect(updater.nowResult == .canceled(installsOnQuit: "2.1"))
        rig.idle = 999
        updater.tick()
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.relaunches == 0)
    }

    @Test func consentStaysAsChosenThroughEveryOneClickPath() {
        for choice in [UpdateConsent.undecided, .off, .notify, .automatic] {
            let rig = Rig()
            let updater = rig.make()
            if choice != .undecided { updater.setConsent(choice) }
            let settings = (
                rig.engine.answer, rig.engine.automaticallyChecksForUpdates,
                rig.engine.automaticallyDownloadsUpdates
            )

            updater.handle(request(.check))
            staged(rig, updater)
            updater.handle(request(.cancel, session: updater.nowSession))
            updater.checkForUpdates()
            updater.handle(request(.start, session: updater.nowSession))
            updater.updateNowCanRetry {}
            rig.engine.live = false
            updater.updateNowFailed("Stopped.")
            updater.updateNow(from: .menu)
            #expect(updater.updateNowFound(offer()) == .install)
            updater.updateNowEnded(.upToDate)
            rig.freeBytes = nil
            updater.updateNow(from: .menu)
            _ = updater.updateNowFound(offer())
            rig.libraryUnavailable = true
            updater.updateNow(from: .menu)

            #expect(updater.consent == choice)
            #expect(rig.engine.answer == settings.0)
            #expect(rig.engine.automaticallyChecksForUpdates == settings.1)
            #expect(rig.engine.automaticallyDownloadsUpdates == settings.2)
        }
    }

    @Test func readinessAnswersEachCheckWithTheLibraryAndSigning() {
        let rig = Rig()
        let updater = rig.make()
        var measure: [(@MainActor @Sendable (UpdateLibraryProof?) -> Void)] = []
        var cutoffs: [Date] = []
        updater.measureLibrary = { cutoff, done in
            cutoffs.append(cutoff)
            measure.append(done)
        }
        let asked = Date(timeIntervalSince1970: 1_800_000_010)
        let first = request(.check, at: asked)
        updater.handle(first)
        #expect(updater.answers.isEmpty)
        measure.removeFirst()(UpdateLibraryProof(schema: 12, history: true))
        #expect(cutoffs == [asked])
        let report = AppUpdateMenuState(updater, info: [:]).report(at: rig.now)
        let checked = report.answer(to: first.id)
        #expect(checked?.outcome == .checked)
        #expect(checked?.running == false)
        #expect(checked?.session == nil)
        #expect(
            checked?.readiness
                == AppUpdateReport.Readiness(
                    signed: true,
                    schema: 12,
                    history: true,
                    historyBefore: asked
                )
        )
        #expect(checked?.readiness?.isComplete == true)
        let later = rig.now + AppUpdateMenuState.answersShownFor
        #expect(AppUpdateMenuState(updater, info: [:]).report(at: later).answers == nil)
        #expect(AppUpdateMenuState(updater, info: [:]).report(at: rig.now - 1).answers == nil)
        #expect(rig.engine.starts == 0)
        #expect(rig.engine.begins == 0)

        let before = Date(timeIntervalSince1970: 1_799_990_000)
        var second = request(.check, at: asked + 1)
        second.historyBefore = before
        updater.handle(second)
        #expect(cutoffs.last == before)
        measure.removeFirst()(nil)
        let closed = answer(updater, second)?.readiness
        #expect(
            closed
                == AppUpdateReport.Readiness(
                    signed: true,
                    schema: nil,
                    history: nil,
                    historyBefore: before
                )
        )
        #expect(closed?.isComplete == false)

        rig.signing = .notDeveloperID
        let third = request(.check, at: asked + 2)
        updater.handle(third)
        measure.removeFirst()(UpdateLibraryProof(schema: 12, history: false))
        #expect(answer(updater, third)?.readiness?.signed == false)
        #expect(answer(updater, third)?.readiness?.isComplete == false)
        #expect(
            AppUpdateReport.Readiness(signed: true, schema: 3, history: false, historyBefore: asked)
                .isComplete
        )
        #expect(
            !AppUpdateReport.Readiness(signed: true, schema: 3, history: false, historyBefore: nil)
                .isComplete
        )
    }

    @Test func aDownloadedUpdateCanceledBeforeItStagesStaysHeldThroughCheckForUpdates() {
        let rig = Rig()
        let updater = rig.make()
        rig.idle = 999
        updater.updateNow(from: .menu)
        #expect(updater.updateNowFound(offer(downloaded: true)) == .install)
        updater.cancelUpdateNow()
        #expect(rig.engine.live)
        updater.checkForUpdates()
        updater.setConsent(.automatic)
        let postponed = updater.postponeRelaunch(version: "2.1") { rig.relaunches += 1 }
        #expect(postponed)
        #expect(updater.waitingFor == .restartChoice)
        #expect(updater.nowResult == .canceled(installsOnQuit: "2.1"))
        updater.checkForUpdates()
        updater.tick()
        rig.advance(AppUpdater.restartNotice)
        rig.advance(AppUpdater.restartWatch)
        updater.tick()
        #expect(rig.relaunches == 0)

        rig.wait = .inCall
        updater.updateNow(from: .menu)
        #expect(updater.nowStep == .waiting("2.1"))
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.relaunches == 0)
        rig.wait = nil
        updater.tick()
        #expect(updater.nowStep == .restarting("2.1"))
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.relaunches == 1)
        #expect(updater.consent == .automatic)
    }

    @Test func noLateCallbackUndoesACancel() {
        let rig = Rig()
        let updater = rig.make()
        updater.setConsent(.automatic)
        rig.idle = 999
        updater.updateNow(from: .command)
        #expect(updater.updateNowFound(offer()) == .install)
        updater.cancelUpdateNow()
        #expect(updater.updateNowFound(offer()) == .decline)
        updater.updateNowEnded(.upToDate)
        updater.updateNowCanRetry { rig.relaunches += 1 }
        #expect(updater.nowResult == .canceled(installsOnQuit: nil))
        rig.download(updater, version: "2.1")
        updater.checkForUpdates()
        updater.tick()
        rig.advance(AppUpdater.restartNotice)
        rig.advance(AppUpdater.retryGap)
        updater.tick()
        let postponed = updater.postponeRelaunch(version: "2.1") { rig.relaunches += 1 }
        #expect(postponed)
        updater.tick()
        rig.advance(AppUpdater.restartWatch)
        #expect(rig.installs == 0)
        #expect(rig.relaunches == 0)
        #expect(updater.waitingFor == .restartChoice)
    }

    @Test func aCancelBeforeAnythingIsStagedNeverHoldsALaterStandardInstall() {
        let rig = Rig()
        let updater = rig.make()
        rig.idle = 999
        updater.updateNow(from: .menu)
        updater.cancelUpdateNow()
        #expect(rig.engine.live)
        #expect(updater.nowResult == .canceled(installsOnQuit: nil))
        rig.close(updater)
        var standard = updater.postponeRelaunch(version: "2.2") { rig.relaunches += 1 }
        #expect(!standard)
        #expect(updater.waitingFor == nil)
        updater.checkForUpdates()
        #expect(rig.engine.checks == 1)

        let quiet = Rig()
        let other = quiet.make()
        quiet.idle = 999
        var finish: (@MainActor @Sendable (SignedUpdateIdentity.Status) -> Void)?
        other.verifySigning = { finish = $0 }
        other.updateNow(from: .menu)
        other.cancelUpdateNow()
        finish?(.eligible(team: "TEST"))
        #expect(!quiet.engine.live)
        #expect(quiet.engine.begins == 0)
        standard = other.postponeRelaunch(version: "2.2") { quiet.relaunches += 1 }
        #expect(!standard)
    }

    @Test func cancelAfterTheHandoffIsRefusedAndSaysSo() {
        let rig = Rig()
        let updater = rig.make()
        staged(rig, updater)
        #expect(AppUpdateMenuState(updater, info: [:]).report(at: rig.now).cancelable == true)
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.relaunches == 1)
        #expect(updater.nowStep == .handedOff("2.1"))
        let shown = AppUpdateMenuState(updater, info: [:])
        #expect(shown.nowButtons(reachable: true).isEmpty)
        #expect(
            shown.menuLines(at: rig.now) == [
                "Recall is restarting now to install 2.1. It’s too late to cancel."
            ]
        )
        #expect(shown.activityLabel == "Restarting")

        let sent = request(.cancel, session: updater.nowSession)
        updater.handle(sent)
        updater.cancelUpdateNow()
        #expect(updater.nowStep == .handedOff("2.1"))
        #expect(updater.nowResult == nil)
        #expect(rig.engine.cancels == 0)
        let report = AppUpdateMenuState(updater, info: [:]).report(at: rig.now)
        #expect(report.answer(to: sent.id)?.outcome == .tooLate)
        #expect(report.answer(to: sent.id)?.line == report.line)
        #expect(report.phase == .restarting)
        #expect(report.cancelable == false)
        #expect(report.line.contains("too late to cancel"))
        updater.updateNow(from: .menu)
        updater.checkForUpdates()
        updater.tick()
        #expect(rig.engine.begins == 1)
        #expect(updater.nowStep == .handedOff("2.1"))
        #expect(rig.relaunches == 1)

        let automatic = Rig()
        let other = automatic.make()
        automatic.download(other)
        other.updateNow(from: .menu)
        automatic.advance(AppUpdater.restartNotice)
        #expect(automatic.installs == 1)
        #expect(other.nowStep == .handedOff("2.0"))
        other.cancelUpdateNow()
        #expect(other.nowStep == .handedOff("2.0"))
        #expect(!other.postponeRelaunch(version: "2.0") { automatic.relaunches += 1 })
        automatic.advance(AppUpdater.retryGap)
        other.tick()
        #expect(automatic.installs == 1)
    }

    @Test func everyOneClickUpdateFirstConfirmsTheOpenLibrary() {
        for origin in [UpdateNowOrigin.menu, .command] {
            let rig = Rig()
            rig.library = nil
            let updater = rig.make()
            updater.updateNow(from: origin)
            #expect(rig.cutoffs == [rig.now])
            #expect(rig.engine.begins == 0)
            #expect(updater.nowStep == nil)
            #expect(updater.nowResult == .libraryUnready)
            let report = AppUpdateMenuState(updater, info: [:]).report(at: rig.now)
            #expect(report.phase == .stopped)
            #expect(report.line.contains("couldn’t confirm that its library is open"))

            rig.library = UpdateLibraryProof(schema: 12, history: false)
            updater.updateNow(from: origin)
            #expect(rig.engine.begins == 1)
            #expect(updater.nowStep == .checking)
        }

        let rig = Rig()
        let updater = rig.make()
        var measured: (@MainActor @Sendable (UpdateLibraryProof?) -> Void)?
        updater.measureLibrary = { _, done in measured = done }
        updater.updateNow(from: .menu)
        updater.cancelUpdateNow()
        measured?(UpdateLibraryProof(schema: 12, history: true))
        #expect(rig.engine.begins == 0)
        #expect(updater.nowResult == .canceled(installsOnQuit: nil))
    }

    @Test func requestsInTheSameMomentAreEachAnsweredByTheirOwnID() {
        let rig = Rig()
        let updater = rig.make()
        let moment = Date(timeIntervalSince1970: 1_800_000_020)
        let first = request(.start, at: moment)
        let second = request(.join, at: moment)
        updater.handle(first)
        let third = request(.cancel, session: updater.nowSession, at: moment)
        updater.handle(
            UpdateNowRequest(
                id: second.id,
                action: .join,
                requestedAt: moment,
                launchID: second.launchID,
                session: updater.nowSession
            )
        )
        updater.handle(third)
        let report = AppUpdateMenuState(updater, info: [:]).report(at: rig.now)
        #expect(report.answer(to: first.id)?.outcome == .started)
        #expect(report.answer(to: second.id)?.outcome == .joined)
        #expect(report.answer(to: third.id)?.outcome == .canceled)
        var sent: [UpdateNowRequest] = []
        for offset in 0..<20 {
            let next = request(.check, at: moment + Double(offset))
            sent.append(next)
            updater.handle(next)
        }
        #expect(updater.answers.count == AppUpdater.answersKept)
        #expect(updater.answers.last?.request == sent.last?.id)
        #expect(
            AppUpdateMenuState(updater, info: [:]).report(at: rig.now).answer(to: first.id) == nil
        )
    }

    @Test func aCancelActsOnlyOnTheSessionTheCommandSaw() {
        let rig = Rig()
        let updater = rig.make()
        let sawNothing = request(.cancel)
        updater.updateNow(from: .menu)
        let started = updater.nowSession
        updater.handle(sawNothing)
        #expect(answer(updater, sawNothing)?.outcome == .refused)
        #expect(answer(updater, sawNothing)?.line == AppUpdater.otherSessionLine)
        #expect(updater.nowStep == .checking)
        #expect(rig.engine.cancels == 0)

        let sawIt = request(.cancel, session: started)
        updater.handle(sawIt)
        #expect(answer(updater, sawIt)?.outcome == .canceled)
        #expect(rig.engine.cancels == 1)
        rig.close(updater)

        let sawCanceled = request(.cancel, session: started)
        updater.updateNow(from: .menu)
        #expect(updater.nowSession != started)
        updater.handle(sawCanceled)
        #expect(answer(updater, sawCanceled)?.outcome == .refused)
        #expect(updater.nowStep == .checking)
        #expect(rig.engine.cancels == 1)
    }

    @Test func aHandedOffRestartIsTooLateOnlyForTheCommandThatSawIt() {
        let rig = Rig()
        let updater = rig.make()
        staged(rig, updater)
        rig.advance(AppUpdater.restartNotice)
        #expect(updater.nowStep == .handedOff("2.1"))
        let other = request(.cancel, session: UUID())
        updater.handle(other)
        #expect(answer(updater, other)?.outcome == .refused)
        let same = request(.cancel, session: updater.nowSession)
        updater.handle(same)
        #expect(answer(updater, same)?.outcome == .tooLate)
        #expect(rig.engine.cancels == 0)
    }

    @Test(arguments: [UpdateConsent.automatic, .notify])
    func aOneClickIntentNeverCarriesOverToALaterDownload(consent: UpdateConsent) {
        let rig = Rig()
        let updater = rig.make()
        updater.setConsent(consent)
        rig.download(updater, version: "2.0")
        updater.updateNow(from: .menu)
        #expect(updater.nowStep == .restarting("2.0"))
        rig.advance(AppUpdater.restartNotice)
        #expect(rig.installs == 1)
        #expect(updater.nowStep == .handedOff("2.0"))
        rig.advance(AppUpdater.restartWatch)
        #expect(updater.nowResult == .notRestarted("2.0", canRetry: true))

        rig.interacting = true
        rig.download(updater, version: "2.1")
        rig.advance(AppUpdater.retryGap)
        updater.tick()
        #expect(rig.installs == 1)
        #expect(updater.waitingFor != nil)
        if consent == .automatic {
            #expect(updater.waitingFor == updater.currentWait(requested: false))
            rig.interacting = false
            rig.idle = 999
            updater.tick()
            #expect(rig.installs == 2)
        } else {
            #expect(updater.waitingFor == .restartChoice)
        }
    }

    @Test func aCancelWithNothingRunningSaysWhatIsStillDownloaded() {
        let rig = Rig()
        let updater = rig.make()
        staged(rig, updater)
        updater.cancelUpdateNow()
        let held = request(.cancel)
        updater.handle(held)
        #expect(answer(updater, held)?.outcome == .held)
        #expect(
            answer(updater, held)?.line
                == "Nothing is running to cancel. Recall 2.1 is downloaded and may install when you quit Recall."
        )
        let shownAt = updater.nowResultAt
        rig.now += 30
        updater.checkForUpdates()
        #expect(updater.nowResultAt == rig.now)
        #expect(updater.nowResultAt != shownAt)
        #expect(updater.nowResult == .canceled(installsOnQuit: "2.1"))
        #expect(rig.engine.checks == 1)
    }

    @Test func aNewLaunchStartsWithNothingPending() {
        let rig = Rig()
        let first = rig.make()
        staged(rig, first)
        let second = rig.make()
        second.tick()
        rig.advance(AppUpdater.restartNotice)
        #expect(second.nowStep == nil)
        #expect(second.pendingVersion == nil)
        #expect(second.answers.isEmpty)
        #expect(rig.relaunches == 1)
    }

    @Test func automaticUpdatesWithoutARequestKeepTheirOwnRules() {
        let rig = Rig()
        let updater = rig.make()
        updater.setConsent(.automatic)
        rig.download(updater)
        rig.idle = UpdateWait.quietInput
        updater.tick()
        #expect(rig.installs == 1)
        #expect(updater.nowStep == nil)
        #expect(rig.engine.begins == 0)
    }

    @Test func resultsAndReportsExpireAndStayTruthful() {
        let rig = Rig()
        let updater = rig.make()
        let sent = request(.start)
        updater.handle(sent)
        var shown = AppUpdateMenuState(updater, info: [:])
        #expect(shown.report(at: rig.now).phase == .checking)
        #expect(shown.report(at: rig.now).answer(to: sent.id)?.outcome == .started)
        updater.updateNowEnded(.upToDate)
        shown = AppUpdateMenuState(updater, info: [:])
        #expect(shown.menuLines(at: rig.now) == ["Recall is up to date."])
        #expect(shown.report(at: rig.now).phase == .upToDate)
        let later = rig.now + UpdateNowResult.shownFor
        #expect(shown.menuLines(at: later).isEmpty)
        #expect(shown.report(at: later).phase == .available)
        #expect(shown.report(at: later).answers == nil)
        #expect(shown.report(at: rig.now - 1).phase == .available)
    }

}

@MainActor
@Test func onlyACopyThatCanInstallWatchesOrClearsUpdateRequests() throws {
    let data = FileManager.default.temporaryDirectory
        .appendingPathComponent("update-desk-" + UUID().uuidString.prefix(8), isDirectory: true)
    try FileManager.default.createDirectory(
        at: data,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let leftover = UpdateNowRequest(action: .start, requestedAt: Date(), launchID: UUID())
    try box.post(leftover)
    try Data("kept".utf8).write(to: box.folder.appendingPathComponent("notes.txt"))
    func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: box.folder.path)) ?? []).sorted()
    }

    let unable = AppUpdater(availability: .unavailable(.notConfigured)) { _ in FakeEngine() }
    #expect(UpdateNowDesk.open(in: data, launch: UUID(), for: unable) == nil)
    #expect(names() == [leftover.id.uuidString + ".json", "notes.txt"])
    let refused = AppUpdateMenuState(unable, info: [:]).report(at: Date())
    #expect(refused.phase == .unavailable)
    #expect(!refused.takesRequests)
    #expect(refused.answers == nil)

    let able = AppUpdater(availability: .ready(feed: UpdaterFixture.feed)) { _ in FakeEngine() }
    let desk = try #require(UpdateNowDesk.open(in: data, launch: UUID(), for: able))
    #expect(desk.box.folder == box.folder)
    #expect(names() == [UpdateNowBox.lockName, "notes.txt"].sorted())
    #expect(AppUpdateMenuState(able, info: [:]).report(at: Date()).takesRequests)
}

@MainActor
@Test func aRequestTakenTooLateIsRefusedUnderItsOwnID() throws {
    let data = FileManager.default.temporaryDirectory
        .appendingPathComponent("update-desk-" + UUID().uuidString.prefix(8), isDirectory: true)
    try FileManager.default.createDirectory(
        at: data,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: data) }
    let engine = FakeEngine()
    let updater = AppUpdater(availability: .ready(feed: UpdaterFixture.feed)) { _ in engine }
    let launch = UUID()
    let desk = try #require(UpdateNowDesk.open(in: data, launch: launch, for: updater))
    let now = Date()
    let late = UpdateNowRequest(
        action: .start,
        requestedAt: now.addingTimeInterval(-UpdateNowRequest.lifetime - 1),
        launchID: launch
    )
    try desk.box.post(late)

    let taken = desk.poll(updater: updater) { now }

    #expect(taken.expired == [late])
    #expect(taken.fresh.isEmpty)
    #expect(answer(updater, late)?.outcome == .refused)
    #expect(answer(updater, late)?.line == AppUpdater.lateLine)
    #expect(updater.nowStep == nil)
    #expect(engine.begins == 0)
}

@MainActor
@Test func aRequestThatGoesStaleBetweenClaimAndDispatchIsRefused() throws {
    let data = FileManager.default.temporaryDirectory
        .appendingPathComponent("update-desk-" + UUID().uuidString.prefix(8), isDirectory: true)
    try FileManager.default.createDirectory(
        at: data,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: data) }
    let engine = FakeEngine()
    let updater = AppUpdater(availability: .ready(feed: UpdaterFixture.feed)) { _ in engine }
    let launch = UUID()
    let desk = try #require(UpdateNowDesk.open(in: data, launch: launch, for: updater))
    let asked = Date()
    let start = UpdateNowRequest(action: .start, requestedAt: asked, launchID: launch)
    try desk.box.post(start)
    var reads = 0

    let taken = desk.poll(updater: updater) {
        reads += 1
        return asked.addingTimeInterval(reads == 1 ? 1 : UpdateNowRequest.lifetime + 1)
    }

    #expect(taken.fresh.isEmpty)
    #expect(taken.expired == [start])
    #expect(answer(updater, start)?.line == AppUpdater.lateLine)
    #expect(updater.nowStep == nil)
    #expect(updater.nowSession == nil)
    #expect(engine.begins == 0)

    let next = UpdateNowRequest(action: .check, requestedAt: Date(), launchID: launch)
    try desk.box.post(next)
    #expect(desk.poll(updater: updater).fresh == [next])
}
