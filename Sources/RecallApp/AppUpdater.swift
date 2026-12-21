import Foundation
import Observation
import RecallKit

@MainActor
protocol UpdateEngine: AnyObject {
    var answer: Bool? { get }
    var canCheckForUpdates: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    func start() throws
    func checkForUpdates()
    var holdsUpdateNowSession: Bool { get }
    func beginUpdateNow() -> Bool
    func cancelUpdateNow()
}

@MainActor
@Observable
final class AppUpdater: UpdateNowOwner {
    static let willRelaunch = Notification.Name("RecallAppUpdaterWillRelaunch")
    static let retryGap: TimeInterval = 60
    static let restartNotice: TimeInterval = 10
    static let restartWatch: TimeInterval = 60
    static let answersKept = 8

    private(set) var availability: UpdateAvailability
    private(set) var consent = UpdateConsent.undecided
    private(set) var canCheckForUpdates = false
    private(set) var isStarted = false
    private(set) var offeredVersion: String? = nil
    private(set) var pendingVersion: String? = nil
    private(set) var waitingFor: UpdateWait? = nil
    private(set) var nowStep: UpdateNowStep? = nil
    private(set) var nowResult: UpdateNowResult? = nil
    private(set) var nowResultAt: Date? = nil
    private(set) var answers: [Date] = []
    private(set) var readiness: AppUpdateReport.Readiness? = nil
    private(set) var readinessAt: Date? = nil
    private(set) var signing: SignedUpdateIdentity.Status? = nil
    private(set) var nowOrigin: UpdateNowOrigin? = nil
    private(set) var nowSession: UUID? = nil
    var showsOffers = false

    let holds = UpdateHolds()
    @ObservationIgnored var mayStart: () -> Bool = { false }
    @ObservationIgnored var appWait: () -> UpdateWait? = { .busy }
    @ObservationIgnored var idleSeconds: () -> TimeInterval = { 0 }
    @ObservationIgnored var interacting: () -> Bool = { true }
    @ObservationIgnored var log: (String) -> Void = { _ in }
    @ObservationIgnored var verifySigning:
        (@escaping @MainActor @Sendable (SignedUpdateIdentity.Status) -> Void) -> Void = {
            $0(.unverified)
        }
    @ObservationIgnored var measureLibrary:
        (Date, @escaping @MainActor @Sendable (UpdateLibraryProof?) -> Void) -> Void = {
            $1(nil)
        }
    @ObservationIgnored var freeBytes: () -> Int64? = { nil }
    @ObservationIgnored var after:
        (TimeInterval, @escaping @MainActor @Sendable () -> Void) -> Void = {
            delay,
            work in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                work()
            }
        }

    private let clock: () -> Date
    @ObservationIgnored private var engine: (any UpdateEngine)?
    @ObservationIgnored private var install: (() -> Void)?
    @ObservationIgnored private var relaunch: (() -> Void)?
    @ObservationIgnored private var installRequested = false
    @ObservationIgnored private var lastInstall: Date?
    @ObservationIgnored private var restartAt: Date?
    @ObservationIgnored private var restartDeferred = false
    @ObservationIgnored private var retryRelaunch: (() -> Void)?
    @ObservationIgnored private var waitsForQuit: String?
    @ObservationIgnored private var session = 0

    init(
        availability: UpdateAvailability,
        clock: @escaping () -> Date = Date.init,
        makeEngine: @MainActor (AppUpdater) -> any UpdateEngine
    ) {
        self.availability = availability
        self.clock = clock
        guard case .ready = availability else { return }
        engine = makeEngine(self)
        refresh()
    }

    var isAvailable: Bool {
        if case .ready = availability { true } else { false }
    }

    var mayCheck: Bool {
        isAvailable && (canCheckForUpdates || !isStarted)
    }

    func hold(_ reason: UpdateHolds.Reason) -> UpdateHold {
        holds.take(reason)
    }

    func tick() {
        guard isAvailable else { return }
        start(force: false)
        refresh()
        proceedIfSafe()
    }

    func setConsent(_ choice: UpdateConsent) {
        guard choice != .undecided, start(force: true), let engine else { return }
        engine.automaticallyChecksForUpdates = choice.checksAutomatically
        engine.automaticallyDownloadsUpdates = choice.downloadsAutomatically
        log("update consent set to \(choice.rawValue)")
        refresh()
        proceedIfSafe()
    }

    var answered: Date? { answers.last }

    func checkForUpdates() {
        releaseDeferral()
        let fresh = !isStarted
        guard start(force: true), let engine, fresh || engine.canCheckForUpdates else { return }
        engine.checkForUpdates()
        refresh()
    }

    var mayUpdateNow: Bool {
        guard isAvailable else { return false }
        switch signing {
        case nil, .eligible?: return true
        case .notDeveloperID?, .unverified?: return false
        }
    }

    func checkReadiness(answering request: Date, historyBefore: Date? = nil) {
        let cutoff = historyBefore ?? request
        verifySigning { [weak self] status in
            guard let self else { return }
            self.signing = status
            self.measureLibrary(cutoff) { [weak self] proof in
                guard let self else { return }
                let signed = if case .eligible = status { true } else { false }
                self.readiness = AppUpdateReport.Readiness(
                    request: request,
                    signed: signed,
                    schema: proof?.schema,
                    history: proof?.history,
                    historyBefore: cutoff
                )
                self.readinessAt = self.clock()
                self.remember(request)
            }
        }
    }

    func updateNow(from origin: UpdateNowOrigin, answering request: Date? = nil) {
        if let request { remember(request) }
        guard isAvailable else { return }
        if let step = nowStep {
            if origin == .menu, nowOrigin == .command, step.isStaged {
                nowOrigin = .menu
                proceedIfSafe()
            }
            return
        }
        if let version = waitsForQuit, install == nil, relaunch == nil {
            finish(.notRestarted(version, canRetry: false))
            return
        }
        session += 1
        let current = session
        nowSession = UUID()
        nowOrigin = origin
        nowResult = nil
        nowResultAt = nil
        restartAt = nil
        retryRelaunch = nil
        nowStep = .checking
        log("update now requested from \(origin == .menu ? "the menu" : "the recall command")")
        verifySigning { [weak self] status in
            guard let self, self.session == current, self.nowStep == .checking else { return }
            self.signing = status
            guard case .eligible = status else {
                self.log("update now refused: this copy is not signed for updates")
                self.finish(.notSigned)
                return
            }
            self.measureLibrary(self.clock()) { [weak self] proof in
                guard let self, self.session == current, self.nowStep == .checking else { return }
                guard proof != nil else {
                    self.log("update now refused: the library could not be confirmed")
                    guard self.appWait() == .startupFailed else {
                        self.finish(.libraryUnready)
                        return
                    }
                    let staged = self.install != nil || self.relaunch != nil
                    self.finish(.libraryFailed(installsOnQuit: staged ? self.pendingVersion : nil))
                    return
                }
                self.beginUpdateNow()
            }
        }
    }

    func cancelUpdateNow(answering request: Date? = nil) {
        if let request { remember(request) }
        if case .handedOff(let version) = nowStep {
            log("update now: too late to cancel, \(version) is already installing")
            return
        }
        guard nowStep != nil else { return }
        session += 1
        engine?.cancelUpdateNow()
        let staged = install != nil || relaunch != nil
        restartDeferred = staged || engine?.holdsUpdateNowSession == true
        installRequested = false
        log("update now canceled")
        finish(.canceled(installsOnQuit: staged ? pendingVersion : nil))
        proceedIfSafe()
    }

    func updateNowFound(_ offer: UpdateOffer) -> UpdateOffer.Decision {
        guard nowStep == .checking else { return .decline }
        let decision = offer.decision(freeBytes: freeBytes())
        switch decision {
        case .install:
            nowStep = .downloading(offer.version)
            log("update now: installing \(offer.version)")
        case .attend:
            log("update now: \(offer.version) needs review in the update window")
            finish(.needsAttention(offer.version))
        case .lowSpace(let needed):
            log("update now: not enough free space for \(offer.version)")
            finish(.lowSpace(offer.version, needed))
        case .unknownSpace:
            log("update now: free space for \(offer.version) is unknown")
            finish(.spaceUnknown(offer.version))
        case .decline:
            finish(.canceled(installsOnQuit: nil))
        }
        return decision
    }

    func updateNowEnded(_ result: UpdateNowResult) {
        guard let step = nowStep, !step.isStaged else { return }
        log("update now ended before installing")
        finish(result)
    }

    func updateNowFailed(_ reason: String) {
        log("update now stopped while installing: \(reason)")
        waitsForQuit = nil
        relaunch = nil
        retryRelaunch = nil
        installRequested = false
        if install == nil {
            pendingVersion = nil
            restartDeferred = false
        }
        if waitingFor != nil { waitingFor = nil }
        finish(.stopped(reason))
    }

    func updateNowSessionClosed() {
        releaseDeferral()
        if !restartDeferred, waitingFor == .restartChoice, install == nil, relaunch == nil {
            waitingFor = nil
        }
    }

    func updateNowCanRetry(_ retry: @escaping () -> Void) {
        if case .handedOff = nowStep {
            retryRelaunch = retry
            return
        }
        guard nowStep == nil, let version = waitsForQuit else { return }
        waitsForQuit = nil
        relaunch = retry
        restartDeferred = true
        nowResult = .notRestarted(version, canRetry: true)
        proceedIfSafe()
    }

    private func releaseDeferral() {
        guard install == nil, relaunch == nil, engine?.holdsUpdateNowSession != true else { return }
        restartDeferred = false
    }

    private func remember(_ request: Date) {
        answers.removeAll { $0 == request }
        answers.append(request)
        if answers.count > Self.answersKept {
            answers.removeFirst(answers.count - Self.answersKept)
        }
    }

    private func beginUpdateNow() {
        restartDeferred = false
        if install != nil || relaunch != nil {
            nowStep = .waiting(pendingVersion ?? "")
            installRequested = true
            lastInstall = nil
            proceedIfSafe()
            return
        }
        guard start(force: true), let engine else {
            finish(.stopped("The updater could not start."))
            return
        }
        guard engine.beginUpdateNow() else {
            finish(.busy)
            return
        }
    }

    private func finish(_ result: UpdateNowResult) {
        nowStep = nil
        nowOrigin = nil
        restartAt = nil
        retryRelaunch = nil
        nowResult = result
        nowResultAt = clock()
    }

    func refresh() {
        guard let engine else { return }
        let consent = UpdateConsent(
            answer: engine.answer,
            downloads: engine.automaticallyDownloadsUpdates
        )
        if self.consent != consent { self.consent = consent }
        let canCheck = isStarted && engine.canCheckForUpdates
        if canCheckForUpdates != canCheck { canCheckForUpdates = canCheck }
    }

    func offered(version: String, shownBySparkle: Bool) {
        let shown = shownBySparkle ? nil : version
        if offeredVersion != shown { offeredVersion = shown }
    }

    func attended() {
        if offeredVersion != nil { offeredVersion = nil }
    }

    func installReady(version: String, install: @escaping () -> Void) -> Bool {
        self.install = install
        pendingVersion = version
        offeredVersion = nil
        if relaunch == nil, engine?.holdsUpdateNowSession != true { restartDeferred = false }
        log("update \(version) downloaded and verified, waiting for a safe moment")
        return true
    }

    func postponeRelaunch(version: String, relaunch: @escaping () -> Void) -> Bool {
        if case .handedOff = nowStep {
            log("update \(version) restarts now, after its notice")
            return false
        }
        if nowStep != nil {
            self.relaunch = relaunch
            pendingVersion = version
            offeredVersion = nil
            installRequested = true
            nowStep = .waiting(version)
            log("update \(version) is ready to install")
            proceedIfSafe()
            return true
        }
        if restartDeferred {
            self.relaunch = relaunch
            pendingVersion = version
            offeredVersion = nil
            waitingFor = .restartChoice
            if nowStep == nil, nowResult == .canceled(installsOnQuit: nil) {
                nowResult = .canceled(installsOnQuit: version)
            }
            log("update \(version) waits until you choose to install it")
            return true
        }
        guard let wait = currentWait(requested: true) else { return false }
        self.relaunch = relaunch
        pendingVersion = version
        offeredVersion = nil
        waitingFor = wait
        log("update relaunch postponed: \(wait.explanation)")
        return true
    }

    func relaunching() {
        log("relaunching to finish the update")
        NotificationCenter.default.post(name: Self.willRelaunch, object: self)
    }

    func currentWait(requested: Bool) -> UpdateWait? {
        UpdateWait.decide(
            requested: requested,
            holds: holds.active,
            app: appWait(),
            idle: idleSeconds(),
            interacting: interacting()
        )
    }

    @discardableResult
    private func start(force: Bool) -> Bool {
        if isStarted { return true }
        guard let engine, force || (consent != .undecided && mayStart()) else { return false }
        do {
            try engine.start()
        } catch {
            log("updater did not start: \(error.localizedDescription)")
            self.engine = nil
            availability = .unavailable(.failedToStart)
            canCheckForUpdates = false
            return false
        }
        isStarted = true
        return true
    }

    private func proceedIfSafe() {
        if case .handedOff = nowStep { return }
        if let relaunch {
            let wait =
                restartDeferred ? .restartChoice : currentWait(requested: nowOrigin != .command)
            guard settle(wait) else { return }
            self.relaunch = nil
            waitingFor = nil
            handOff()
            relaunch()
            return
        }
        guard let install else {
            if waitingFor != nil { waitingFor = nil }
            return
        }
        let wait: UpdateWait? =
            if restartDeferred {
                .restartChoice
            } else if let nowOrigin {
                currentWait(requested: nowOrigin == .menu)
            } else if consent == .automatic || installRequested {
                currentWait(requested: installRequested)
            } else {
                .restartChoice
            }
        guard settle(wait) else { return }
        let now = clock()
        if let lastInstall, now >= lastInstall, now.timeIntervalSince(lastInstall) < Self.retryGap {
            return
        }
        lastInstall = now
        log("installing update \(pendingVersion ?? "") now")
        handOff()
        install()
    }

    private func handOff() {
        guard let version = nowStep?.version else { return }
        nowStep = .handedOff(version)
        watchRestart()
    }

    private func settle(_ wait: UpdateWait?) -> Bool {
        if waitingFor != wait { waitingFor = wait }
        guard let step = nowStep else { return wait == nil }
        guard step.isStaged else { return false }
        let version = step.version ?? pendingVersion ?? ""
        guard wait == nil else {
            restartAt = nil
            if nowStep != .waiting(version) { nowStep = .waiting(version) }
            return false
        }
        let current = clock()
        guard let restartAt else {
            restartAt = current.addingTimeInterval(Self.restartNotice)
            nowStep = .restarting(version)
            log("restarting in \(Int(Self.restartNotice)) seconds to install \(version)")
            after(Self.restartNotice) { [weak self] in self?.tick() }
            return false
        }
        return current >= restartAt
    }

    private func watchRestart() {
        guard nowStep != nil else { return }
        let current = session
        after(Self.restartWatch) { [weak self] in
            guard let self, self.session == current, case .handedOff(let version) = self.nowStep
            else { return }
            self.log("update now: Recall did not restart")
            if let retry = self.retryRelaunch {
                self.retryRelaunch = nil
                self.relaunch = retry
            }
            let canRetry = self.relaunch != nil || self.install != nil
            if canRetry {
                self.restartDeferred = true
                self.waitingFor = .restartChoice
            } else {
                self.waitsForQuit = version
            }
            self.finish(.notRestarted(version, canRetry: canRetry))
        }
    }
}
