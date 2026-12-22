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
    static let changedLine =
        "Recall’s update state changed while this command was asking, so nothing was started. Run `recall update-now --follow` to see what is running."
    static let otherSessionLine =
        "The update running now started after this command looked, so it wasn’t canceled. Run `recall update-now --cancel` again to stop it."
    static let lateLine =
        "Recall got this request too late, so it didn’t act on it. Run the command again."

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
    private(set) var answers: [AppUpdateReport.Answer] = []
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
    @ObservationIgnored var wayBack: () -> UpdateWait? = { nil }
    @ObservationIgnored var watchRelaunch: () -> Void = {}
    @ObservationIgnored var endWatch: () -> Void = {}
    @ObservationIgnored var libraryUnavailable: () -> Bool = { false }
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
    @ObservationIgnored private var failedVersion: String?
    @ObservationIgnored private var isWatched = false
    @ObservationIgnored private var fellThroughWhileQuitting = false
    @ObservationIgnored var isQuitting = false {
        didSet {
            guard !isQuitting, fellThroughWhileQuitting else { return }
            fellThroughWhileQuitting = false
            relaunchFailed()
        }
    }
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

    func checkForUpdates() {
        releaseDeferral()
        if nowStep == nil, restartDeferred, relaunch != nil || install != nil,
            case .canceled? = nowResult
        {
            nowResultAt = clock()
        }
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

    func handle(_ request: UpdateNowRequest) {
        switch request.action {
        case .check: checkReadiness(request)
        case .start: start(request)
        case .join: join(request)
        case .cancel: cancel(request)
        }
    }

    func refuseLate(_ request: UpdateNowRequest) {
        record(request, .refused, line: Self.lateLine)
    }

    private func checkReadiness(_ request: UpdateNowRequest) {
        let cutoff = request.historyBefore ?? request.requestedAt
        verifySigning { [weak self] status in
            guard let self else { return }
            self.signing = status
            self.measureLibrary(cutoff) { [weak self] proof in
                guard let self else { return }
                let signed = if case .eligible = status { true } else { false }
                self.record(
                    request,
                    .checked,
                    readiness: AppUpdateReport.Readiness(
                        signed: signed,
                        schema: proof?.schema,
                        history: proof?.history,
                        historyBefore: cutoff
                    )
                )
            }
        }
    }

    private func start(_ request: UpdateNowRequest) {
        if case .unavailable(let reason) = availability {
            let line = ([reason.explanation] + [reason.nextStep].compactMap { $0 })
                .joined(separator: " ")
            record(request, .refused, line: line)
            return
        }
        guard nowStep == nil, nowSession == request.session else {
            record(request, .refused, line: Self.changedLine)
            return
        }
        let previous = nowSession
        updateNow(from: .command)
        guard nowSession != previous else {
            record(request, .refused, line: nowResult?.line ?? Self.changedLine)
            return
        }
        record(request, .started)
    }

    private func join(_ request: UpdateNowRequest) {
        guard let session = request.session, session == nowSession else {
            record(request, .refused, line: Self.changedLine)
            return
        }
        guard nowStep != nil else {
            record(request, .idle, line: nowResult?.line ?? "No update is running.")
            return
        }
        record(request, .joined)
    }

    private func cancel(_ request: UpdateNowRequest) {
        guard let step = nowStep else {
            let ended = request.session != nil && request.session == nowSession
            if let held = heldLine {
                record(request, .held, line: held)
                return
            }
            record(
                request,
                .idle,
                line: ended
                    ? nowResult?.line ?? "The update already ended." : "No update was in progress."
            )
            return
        }
        guard request.session == nowSession else {
            record(request, .refused, line: Self.otherSessionLine)
            return
        }
        if case .handedOff = step {
            record(request, .tooLate, line: step.line)
            return
        }
        let session = nowSession
        cancelUpdateNow()
        record(request, .canceled, session: session)
    }

    private func record(
        _ request: UpdateNowRequest,
        _ outcome: AppUpdateReport.Answer.Outcome,
        session: UUID? = nil,
        line: String? = nil,
        readiness: AppUpdateReport.Readiness? = nil
    ) {
        let answer = AppUpdateReport.Answer(
            request: request.id,
            outcome: outcome,
            at: clock(),
            session: session ?? nowSession,
            running: nowStep != nil,
            line: line ?? (outcome == .canceled ? nowResult?.line : nil),
            readiness: readiness
        )
        answers.removeAll { $0.request == request.id }
        answers.append(answer)
        if answers.count > Self.answersKept {
            answers.removeFirst(answers.count - Self.answersKept)
        }
    }

    func updateNow(from origin: UpdateNowOrigin) {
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
                    guard self.libraryUnavailable() else {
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

    func cancelUpdateNow() {
        if case .handedOff(let version) = nowStep {
            log("update now: too late to cancel, \(version) is already installing")
            return
        }
        guard nowStep != nil else { return }
        log("update now canceled")
        stop { .canceled(installsOnQuit: $0) }
    }

    private var heldLine: String? {
        if let version = waitsForQuit {
            return
                "Nothing is running to cancel. Recall \(version) may install when you quit Recall."
        }
        guard install != nil || relaunch != nil, let version = pendingVersion else { return nil }
        return
            "Nothing is running to cancel. Recall \(version) is downloaded and may install when you quit Recall."
    }

    private func stop(_ result: (String?) -> UpdateNowResult) {
        session += 1
        engine?.cancelUpdateNow()
        let staged = install != nil || relaunch != nil
        restartDeferred = staged || engine?.holdsUpdateNowSession == true
        installRequested = false
        finish(result(staged ? pendingVersion : nil))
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
        relaunchFailed()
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

    private func beginUpdateNow() {
        if install != nil || relaunch != nil {
            restartDeferred = false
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
        if nowStep == nil { installRequested = false }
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

    func returned(_ result: UpdateWayBack.Result) {
        failedVersion = result.failed
        guard nowStep == nil, nowResult == nil else { return }
        nowResult = .returned(result)
        nowResultAt = result.at
    }

    func refusesInBackground(version: String) -> Bool {
        failedVersion == version
    }

    func relaunchFailed() {
        guard isWatched else { return }
        guard !isQuitting else {
            fellThroughWhileQuitting = true
            return
        }
        isWatched = false
        endWatch()
    }

    func relaunching() {
        isWatched = true
        watchRelaunch()
        log("relaunching to finish the update")
        NotificationCenter.default.post(name: Self.willRelaunch, object: self)
    }

    func currentWait(requested: Bool) -> UpdateWait? {
        let wait = UpdateWait.decide(
            requested: requested,
            holds: holds.active,
            app: appWait(),
            idle: idleSeconds(),
            interacting: interacting()
        )
        return wait ?? wayBack()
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
        if nowStep != nil, libraryUnavailable() {
            log("update now stopped: the library is unavailable")
            stop { .libraryFailed(installsOnQuit: $0) }
            return
        }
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
            self.installRequested = false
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
