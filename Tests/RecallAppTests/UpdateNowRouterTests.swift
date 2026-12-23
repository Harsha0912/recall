import Foundation
import Testing

@testable import RecallApp

@MainActor
private final class FakeOwner: UpdateNowOwner {
    var decision = UpdateOffer.Decision.install
    var offers: [UpdateOffer] = []
    var ended: [UpdateNowResult] = []
    var failed: [String] = []
    var retries: [() -> Void] = []
    var closed = 0
    var windowFailures = 0

    func updateNowFound(_ offer: UpdateOffer) -> UpdateOffer.Decision {
        offers.append(offer)
        return decision
    }

    func updateNowEnded(_ result: UpdateNowResult) {
        ended.append(result)
    }

    func updateNowFailed(_ reason: String) {
        failed.append(reason)
    }

    func updateNowCanRetry(_ retry: @escaping () -> Void) {
        retries.append(retry)
    }

    func updateNowSessionClosed() {
        closed += 1
    }

    func relaunchFailed() {
        windowFailures += 1
    }
}

@MainActor
private final class FakeWindows: StandardUpdateWindows {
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
private final class Session {
    let owner = FakeOwner()
    let windows = FakeWindows()
    let router: UpdateNowRouter
    var checks = 0
    var canceled = 0
    var replies: [UpdateChoice] = []

    init() {
        router = UpdateNowRouter(windows: windows)
        router.owner = owner
    }

    func begin(canCheck: Bool = true) -> Bool {
        router.begin(canCheck: canCheck) { self.checks += 1 }
    }

    func checking() -> UpdateNowRouter.Route {
        router.checking { self.canceled += 1 }
    }

    func found(
        downloaded: Bool = false,
        installing: Bool = false,
        userInitiated: Bool = true
    ) -> (UpdateNowRouter.Route, UpdateChoiceRelay) {
        router.found(
            UpdateOffer(
                version: "2.1",
                bytes: 1_000,
                downloaded: downloaded,
                informationOnly: false,
                majorUpgrade: false,
                installing: installing
            ),
            userInitiated: userInitiated
        ) { self.replies.append($0) }
    }

    func downloading() -> UpdateNowRouter.Route {
        router.downloading { self.canceled += 1 }
    }

    func ready() -> (UpdateNowRouter.Route, UpdateChoiceRelay) {
        router.ready { self.replies.append($0) }
    }

    func throughDownload() {
        #expect(begin())
        #expect(checking() == .handled)
        #expect(found().0 == .handled)
        #expect(downloading() == .handled)
        #expect(router.extracting() == .handled)
    }
}

@MainActor
struct UpdateNowRouterTests {
    @Test func withoutARequestEveryCallbackGoesToTheStandardWindows() {
        let session = Session()
        #expect(session.checking() == .standard)
        let (route, relay) = session.found(userInitiated: false)
        #expect(route == .standard)
        #expect(relay.isWaiting)
        #expect(session.downloading() == .standard)
        #expect(session.router.progress() == .standard)
        #expect(session.router.extracting() == .standard)
        #expect(session.ready().0 == .standard)
        #expect(session.router.installing(terminated: false, retry: {}) == .standard)
        #expect(session.router.installed() == .standard)
        #expect(session.router.notFound(.upToDate) == .standard)
        #expect(session.router.failed("Offline.") == .standard)
        #expect(session.owner.windowFailures == 1)
        #expect(session.router.focus() == .standard)
        session.router.dismissed()
        #expect(session.owner.offers.isEmpty)
        #expect(session.owner.ended.isEmpty)
        #expect(session.owner.failed.isEmpty)
        #expect(session.owner.retries.isEmpty)
        #expect(session.replies.isEmpty)
        #expect(session.canceled == 0)
    }

    @Test func oneRequestRunsTheWholeSessionWithoutShowingWindows() {
        let session = Session()
        session.throughDownload()
        #expect(session.checks == 1)
        #expect(session.router.progress() == .handled)
        let (route, _) = session.ready()
        #expect(route == .handled)
        #expect(session.replies == [.install, .install])
        #expect(session.router.mode == .installing)
        #expect(session.router.focus() == .handled)
        #expect(session.router.installed() == .handled)
        #expect(session.windows.focused == 0)
        #expect(session.windows.dismissed == 0)
        #expect(session.owner.ended.isEmpty)
    }

    @Test func cancelWhileCheckingStopsTheCheckAndDismissesALateOffer() {
        let session = Session()
        #expect(session.begin())
        #expect(session.checking() == .handled)
        session.router.cancel()
        #expect(session.canceled == 1)
        #expect(session.router.mode == .stopping)
        #expect(session.found().0 == .handled)
        #expect(session.replies == [.dismiss])
        session.router.dismissed()
        #expect(session.router.mode == .idle)
        #expect(session.owner.offers.isEmpty)
        #expect(session.owner.ended.isEmpty)
    }

    @Test func cancelBeforeTheDownloadStartsStopsItAsSoonAsItCan() {
        let session = Session()
        #expect(session.begin())
        #expect(session.checking() == .handled)
        #expect(session.found().0 == .handled)
        session.router.cancel()
        #expect(session.canceled == 0)
        #expect(session.downloading() == .handled)
        #expect(session.canceled == 1)
        session.router.dismissed()
        #expect(session.owner.ended.isEmpty)
    }

    @Test func cancelDuringTheDownloadStopsIt() {
        let session = Session()
        #expect(session.begin())
        #expect(session.found().0 == .handled)
        #expect(session.downloading() == .handled)
        session.router.cancel()
        #expect(session.canceled == 1)
        #expect(session.router.notFound(.upToDate) == .handled)
        #expect(session.router.failed("Canceled.") == .handled)
        #expect(session.owner.ended.isEmpty)
        #expect(session.owner.failed.isEmpty)
    }

    @Test func cancelDuringExtractionSkipsTheUpdateWhenItIsReady() {
        let session = Session()
        session.throughDownload()
        session.router.cancel()
        #expect(session.canceled == 0)
        #expect(session.router.mode == .stopping)
        #expect(session.router.progress() == .handled)
        let (route, _) = session.ready()
        #expect(route == .handled)
        #expect(session.replies == [.install, .skip])
        session.router.dismissed()
        #expect(session.router.mode == .idle)
        #expect(session.owner.ended.isEmpty)
        #expect(session.begin())
        #expect(session.checks == 2)
    }

    @Test func cancelAfterTheUpdateIsStagedLeavesItToTheUpdater() {
        let session = Session()
        session.throughDownload()
        _ = session.ready()
        session.router.cancel()
        #expect(session.router.mode == .installing)
        #expect(session.replies == [.install, .install])
        #expect(session.canceled == 0)
    }

    @Test func aDelayedQuitHandsTheRetryToTheUpdaterEachTime() {
        let session = Session()
        session.throughDownload()
        _ = session.ready()
        var retried = 0
        #expect(session.router.installing(terminated: false, retry: { retried += 1 }) == .handled)
        #expect(session.router.installing(terminated: false, retry: { retried += 1 }) == .handled)
        #expect(session.router.installing(terminated: true, retry: { retried += 1 }) == .handled)
        #expect(session.owner.retries.count == 2)
        session.owner.retries.forEach { $0() }
        #expect(retried == 2)
    }

    @Test func endingsBeforeTheUpdateIsStagedAreReportedOnce() {
        let session = Session()
        #expect(session.begin())
        #expect(session.router.notFound(.upToDate) == .handled)
        #expect(session.owner.ended == [.upToDate])
        #expect(session.router.mode == .idle)

        #expect(session.begin())
        #expect(session.found().0 == .handled)
        #expect(session.router.failed("The network connection was lost.") == .handled)
        #expect(session.owner.ended.last == .stopped("The network connection was lost."))
        session.router.dismissed()
        #expect(session.owner.ended.count == 2)

        #expect(session.begin())
        session.router.dismissed()
        #expect(session.owner.ended.last == .stopped("The update ended before it finished."))
        #expect(session.owner.failed.isEmpty)
    }

    @Test func failuresAfterTheUpdateIsStagedReachTheUpdater() {
        let session = Session()
        session.throughDownload()
        _ = session.ready()
        #expect(session.router.failed("The installer couldn’t finish.") == .handled)
        #expect(session.owner.failed == ["The installer couldn’t finish."])
        #expect(session.router.mode == .idle)
        session.router.dismissed()
        #expect(session.owner.failed.count == 1)

        session.throughDownload()
        _ = session.ready()
        session.router.dismissed()
        #expect(session.owner.failed.last == "The update didn’t finish installing.")
        #expect(session.owner.ended.isEmpty)
    }

    @Test func aDownloadedOfferStillExtractsAndACancelIsDeclinedAtReady() {
        let session = Session()
        #expect(session.begin())
        #expect(session.found(downloaded: true).0 == .handled)
        #expect(session.replies == [.install])
        #expect(session.router.mode == .express)
        #expect(session.router.extracting() == .handled)
        session.router.cancel()
        #expect(session.router.mode == .stopping)
        let (route, _) = session.ready()
        #expect(route == .handled)
        #expect(session.replies == [.install, .skip])
        session.router.dismissed()
        #expect(session.router.mode == .idle)
        #expect(session.owner.closed == 1)
    }

    @Test func aResumedInstallIsStagedStraightAway() {
        let session = Session()
        #expect(session.begin())
        #expect(session.found(downloaded: true, installing: true).0 == .handled)
        #expect(session.router.mode == .installing)
        session.router.cancel()
        #expect(session.router.mode == .installing)
        #expect(session.router.failed("The installer couldn’t finish.") == .handled)
        #expect(session.owner.failed == ["The installer couldn’t finish."])
    }

    @Test func offersTheUpdaterTurnsDownAreAnsweredOrShown() {
        for decision in [
            UpdateOffer.Decision.lowSpace(1), .unknownSpace, .decline,
        ] {
            let session = Session()
            session.owner.decision = decision
            #expect(session.begin())
            #expect(session.found().0 == .handled)
            #expect(session.replies == [.dismiss])
            #expect(session.router.mode == .idle)
        }
        let session = Session()
        session.owner.decision = .attend
        #expect(session.begin())
        let (route, relay) = session.found()
        #expect(route == .standard)
        #expect(relay.isWaiting)
        #expect(session.replies.isEmpty)
        #expect(session.router.mode == .idle)
    }

    @Test func aScheduledOfferDuringARequestIsLeftToTheStandardWindows() {
        let session = Session()
        #expect(session.begin())
        let (route, relay) = session.found(userInitiated: false)
        #expect(route == .standard)
        #expect(relay.isWaiting)
        #expect(session.owner.ended == [.busy])
        #expect(session.owner.offers.isEmpty)
    }

    @Test func anOfferAlreadyOnScreenIsTakenOverOnlyWhenTheUpdaterAgrees() {
        let shown = Session()
        _ = shown.found(userInitiated: false)
        #expect(shown.begin())
        #expect(shown.checks == 0)
        #expect(shown.windows.dismissed == 1)
        #expect(shown.replies == [.install])
        #expect(shown.router.mode == .express)

        let review = Session()
        review.owner.decision = .attend
        _ = review.found(userInitiated: false)
        #expect(review.begin())
        #expect(review.windows.focused == 1)
        #expect(review.replies.isEmpty)
        #expect(review.router.mode == .idle)

        let full = Session()
        full.owner.decision = .lowSpace(1)
        let (_, relay) = full.found(userInitiated: false)
        #expect(full.begin())
        #expect(full.replies.isEmpty)
        #expect(relay.isWaiting)
        #expect(full.windows.dismissed == 0)

        let answered = Session()
        let (_, gone) = answered.found(userInitiated: false)
        gone.send(.dismiss)
        #expect(!answered.begin())
    }

    @Test func aReadyUpdateOnScreenIsInstalledByTheRequest() {
        let session = Session()
        let (route, _) = session.ready()
        #expect(route == .standard)
        #expect(session.begin())
        #expect(session.replies == [.install])
        #expect(session.windows.dismissed == 1)
        #expect(session.router.mode == .installing)
    }

    @Test func onlyACanceledSessionReportsThatItClosed() {
        let canceled = Session()
        #expect(canceled.begin())
        canceled.router.cancel()
        #expect(canceled.router.isIntercepting)
        canceled.router.dismissed()
        #expect(canceled.owner.closed == 1)
        #expect(!canceled.router.isIntercepting)
        canceled.router.dismissed()
        #expect(canceled.owner.closed == 1)

        let staged = Session()
        staged.throughDownload()
        _ = staged.ready()
        staged.router.cancel()
        #expect(staged.router.isIntercepting)
        staged.router.dismissed()
        #expect(staged.owner.closed == 0)
        #expect(staged.owner.failed == ["The update didn’t finish installing."])

        let finished = Session()
        #expect(finished.begin())
        #expect(finished.router.notFound(.upToDate) == .handled)
        finished.router.dismissed()
        #expect(finished.owner.closed == 0)
        #expect(finished.owner.ended == [.upToDate])
    }

    @Test func aBusyUpdaterRefusesASecondRequest() {
        let session = Session()
        #expect(!session.begin(canCheck: false))
        #expect(session.begin())
        #expect(!session.begin())
        session.router.cancel()
        #expect(!session.begin())
        session.router.dismissed()
        #expect(session.begin())
        #expect(session.checks == 2)
    }
}
