import Foundation
import RecallKit
import Testing

@testable import RecallApp

@MainActor
private final class QuietWindows: StandardUpdateWindows {
    var focused = 0
    var dismissed = 0

    func showUpdateInFocus() {
        focused += 1
    }

    func dismissUpdateInstallation() {
        dismissed += 1
    }
}

@MainActor
private final class RoutedEngine: UpdateEngine {
    let windows = QuietWindows()
    let router: UpdateNowRouter
    var answer: Bool?
    var canCheckForUpdates = true
    var automaticallyChecksForUpdates = false
    var automaticallyDownloadsUpdates = false
    var sparkleChecks = 0
    var sessionOpen = false
    var replies: [UpdateChoice] = []
    var canceled = 0

    init() {
        router = UpdateNowRouter(windows: windows)
    }

    var holdsUpdateNowSession: Bool { router.isIntercepting }

    func start() throws {}

    func checkForUpdates() {
        sparkleChecks += 1
    }

    func beginUpdateNow() -> Bool {
        router.begin(canCheck: !sessionOpen) { self.sessionOpen = true }
    }

    func cancelUpdateNow() {
        router.cancel()
    }

    func checking() {
        _ = router.checking { self.canceled += 1 }
    }

    func found(_ offer: UpdateOffer) {
        _ = router.found(offer, userInitiated: true) { self.replies.append($0) }
    }

    func downloading() {
        _ = router.downloading { self.canceled += 1 }
    }

    func ready() {
        _ = router.ready { self.replies.append($0) }
    }

    func dismissed() {
        sessionOpen = false
        router.dismissed()
    }
}

@MainActor
private final class Moment {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

@MainActor
private final class Bench {
    let engine: RoutedEngine
    let moment: Moment
    let updater: AppUpdater
    var wait: UpdateWait?
    var idle: TimeInterval = 999
    var libraryUnavailable = false
    var relaunches = 0
    var scheduled: [(at: Date, work: @MainActor @Sendable () -> Void)] = []

    var now: Date {
        get { moment.now }
        set { moment.now = newValue }
    }

    init() {
        let engine = RoutedEngine()
        let moment = Moment()
        self.engine = engine
        self.moment = moment
        updater = AppUpdater(
            availability: .ready(feed: URL(fileURLWithPath: "/")),
            clock: { moment.now }
        ) { _ in engine }
        engine.router.owner = updater
        updater.mayStart = { true }
        updater.appWait = { [unowned self] in self.wait }
        updater.idleSeconds = { [unowned self] in self.idle }
        updater.interacting = { false }
        updater.verifySigning = { $0(.eligible(team: "TEST")) }
        updater.freeBytes = { 8 * 1024 * 1024 * 1024 }
        updater.libraryUnavailable = { [unowned self] in self.libraryUnavailable }
        updater.measureLibrary = { [unowned self] _, done in
            done(self.libraryUnavailable ? nil : UpdateLibraryProof(schema: 10, history: true))
        }
        updater.after = { [unowned self] delay, work in
            self.scheduled.append((self.now + delay, work))
        }
    }

    func advance(_ seconds: TimeInterval) {
        for _ in 0..<Int(seconds * 2) {
            now += 0.5
            let due = scheduled.filter { $0.at <= now }
            scheduled.removeAll { $0.at <= now }
            for item in due { item.work() }
            updater.tick()
        }
    }

    func offer(_ stage: String = "new") -> UpdateOffer {
        UpdateOffer(
            version: "2.1",
            bytes: 1_000_000,
            downloaded: stage != "new",
            informationOnly: false,
            majorUpgrade: false,
            installing: stage == "installing"
        )
    }

    @discardableResult
    func postpone() -> Bool {
        updater.postponeRelaunch(version: "2.1") { self.relaunches += 1 }
    }

    func throughReady() {
        engine.checking()
        engine.found(offer())
        engine.downloading()
        _ = engine.router.extracting()
        engine.ready()
    }
}

@MainActor
struct UpdateNowRoutedTests {
    @Test func theMenuChecksDownloadsGivesNoticeAndRestarts() {
        let bench = Bench()
        bench.updater.updateNow(from: .menu)
        bench.throughReady()
        #expect(bench.engine.replies == [.install, .install])
        #expect(bench.postpone())
        #expect(bench.updater.nowStep == .restarting("2.1"))
        bench.advance(AppUpdater.restartNotice - 1)
        #expect(bench.relaunches == 0)
        bench.advance(1)
        #expect(bench.relaunches == 1)
        #expect(bench.updater.nowStep == .handedOff("2.1"))
    }

    @Test func theCommandWaitsForABreakThenGivesNotice() {
        let bench = Bench()
        bench.idle = 0
        bench.updater.handle(
            UpdateNowRequest(action: .start, requestedAt: bench.now, launchID: UUID())
        )
        bench.throughReady()
        #expect(bench.postpone())
        bench.advance(30)
        #expect(bench.relaunches == 0)
        #expect(bench.updater.nowStep == .waiting("2.1"))
        bench.idle = 999
        bench.updater.tick()
        #expect(bench.updater.nowStep == .restarting("2.1"))
        bench.advance(AppUpdater.restartNotice - 1)
        #expect(bench.relaunches == 0)
        bench.advance(1)
        #expect(bench.relaunches == 1)
    }

    @Test func aStagedCancelHoldsAloneAndThroughCheckForUpdates() {
        for checks in [false, true] {
            let bench = Bench()
            bench.updater.updateNow(from: .menu)
            bench.throughReady()
            bench.postpone()
            bench.updater.cancelUpdateNow()
            #expect(bench.engine.router.mode == .installing)
            if checks { bench.updater.checkForUpdates() }
            bench.advance(AppUpdater.restartWatch + AppUpdater.retryGap)
            #expect(bench.relaunches == 0)
            #expect(bench.updater.waitingFor == .restartChoice)
            #expect(bench.updater.nowResult == .canceled(installsOnQuit: "2.1"))
        }
    }

    @Test(arguments: [UpdateNowOrigin.menu, .command])
    func aCanceledResumedInstallStaysHeldWhenTheNextStartIsRefused(origin: UpdateNowOrigin) {
        let bench = Bench()
        bench.updater.updateNow(from: .menu)
        bench.engine.checking()
        bench.engine.found(bench.offer("installing"))
        #expect(bench.engine.router.mode == .installing)
        bench.updater.cancelUpdateNow()
        if origin == .menu {
            bench.updater.updateNow(from: .menu)
        } else {
            bench.updater.handle(
                UpdateNowRequest(
                    action: .start,
                    requestedAt: bench.now,
                    launchID: UUID(),
                    session: bench.updater.nowSession
                )
            )
        }
        #expect(bench.updater.nowResult == .busy)
        #expect(bench.postpone())
        bench.advance(AppUpdater.restartWatch)
        #expect(bench.relaunches == 0)
        #expect(bench.updater.waitingFor == .restartChoice)
    }

    @Test func aDownloadedOfferCanceledWhileExtractingIsDeclinedAtReady() {
        let bench = Bench()
        bench.updater.updateNow(from: .menu)
        bench.engine.checking()
        bench.engine.found(bench.offer("downloaded"))
        #expect(bench.engine.router.mode == .express)
        _ = bench.engine.router.extracting()
        bench.updater.cancelUpdateNow()
        #expect(bench.engine.router.mode == .stopping)
        bench.libraryUnavailable = true
        bench.updater.updateNow(from: .menu)
        #expect(bench.updater.nowResult == .libraryFailed(installsOnQuit: nil))
        bench.engine.ready()
        #expect(bench.engine.replies == [.install, .skip])
        #expect(bench.postpone())
        bench.advance(AppUpdater.restartWatch)
        #expect(bench.relaunches == 0)
        bench.engine.dismissed()
        bench.advance(AppUpdater.restartWatch)
        #expect(bench.relaunches == 0)
    }

    @Test(arguments: [UpdateNowOrigin.menu, .command])
    func aLibraryLostDuringAnyWaitStopsTheUpdate(origin: UpdateNowOrigin) {
        let bench = Bench()
        bench.wait = .inCall
        if origin == .menu {
            bench.updater.updateNow(from: .menu)
        } else {
            bench.updater.handle(
                UpdateNowRequest(action: .start, requestedAt: bench.now, launchID: UUID())
            )
        }
        bench.throughReady()
        #expect(bench.postpone())
        #expect(bench.updater.nowStep == .waiting("2.1"))
        bench.libraryUnavailable = true
        bench.wait = .startupFailed
        bench.advance(1)
        #expect(bench.updater.nowStep == nil)
        #expect(bench.updater.nowResult == .libraryFailed(installsOnQuit: "2.1"))
        bench.updater.updateNow(from: .menu)
        bench.advance(AppUpdater.restartWatch)
        #expect(bench.relaunches == 0)
        var shown = AppUpdateMenuState(bench.updater, info: [:])
        shown.libraryUnavailable = true
        #expect(shown.nowButtons(reachable: true).isEmpty)
        #expect(shown.waitLine == UpdateWait.startupFailed.explanation)
        #expect(shown.statusLine == "Recall 2.1 is downloaded.")
        #expect(!shown.menuLines(at: bench.now).contains { $0.contains("ready to install") })
        bench.wait = .inCall
        shown = AppUpdateMenuState(bench.updater, info: [:])
        shown.libraryUnavailable = true
        #expect(shown.waitLine == UpdateWait.startupFailed.explanation)
    }

    @Test func aCommandUpgradedFromTheMenuNeverSkipsALostLibrary() {
        let bench = Bench()
        bench.idle = 0
        bench.updater.handle(
            UpdateNowRequest(action: .start, requestedAt: bench.now, launchID: UUID())
        )
        bench.throughReady()
        bench.postpone()
        #expect(bench.updater.nowStep == .waiting("2.1"))
        bench.libraryUnavailable = true
        bench.updater.updateNow(from: .menu)
        bench.advance(AppUpdater.restartWatch)
        #expect(bench.relaunches == 0)
        #expect(bench.updater.nowResult == .libraryFailed(installsOnQuit: "2.1"))

        let held = Bench()
        held.idle = 0
        held.updater.handle(
            UpdateNowRequest(action: .start, requestedAt: held.now, launchID: UUID())
        )
        held.throughReady()
        held.postpone()
        held.advance(AppUpdater.restartWatch)
        #expect(held.relaunches == 0)
        #expect(held.updater.nowStep == .waiting("2.1"))
    }

    @Test func theStandardWindowPathIsUnchangedAfterACanceledSessionCloses() {
        let bench = Bench()
        bench.updater.updateNow(from: .menu)
        bench.engine.checking()
        bench.updater.cancelUpdateNow()
        #expect(bench.engine.canceled == 1)
        bench.engine.dismissed()
        #expect(!bench.engine.router.isIntercepting)
        bench.updater.checkForUpdates()
        #expect(bench.engine.sparkleChecks == 1)
        #expect(!bench.postpone())
    }
}
