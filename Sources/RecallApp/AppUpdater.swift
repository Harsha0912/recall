import Foundation
import Observation

@MainActor
protocol UpdateEngine: AnyObject {
    var answer: Bool? { get }
    var canCheckForUpdates: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    func start() throws
    func checkForUpdates()
}

@MainActor
@Observable
final class AppUpdater {
    static let willRelaunch = Notification.Name("RecallAppUpdaterWillRelaunch")
    static let retryGap: TimeInterval = 60

    private(set) var availability: UpdateAvailability
    private(set) var consent = UpdateConsent.undecided
    private(set) var canCheckForUpdates = false
    private(set) var isStarted = false
    private(set) var offeredVersion: String? = nil
    private(set) var pendingVersion: String? = nil
    private(set) var waitingFor: UpdateWait? = nil
    var showsOffers = false

    let holds = UpdateHolds()
    @ObservationIgnored var mayStart: () -> Bool = { false }
    @ObservationIgnored var appWait: () -> UpdateWait? = { .busy }
    @ObservationIgnored var idleSeconds: () -> TimeInterval = { 0 }
    @ObservationIgnored var interacting: () -> Bool = { true }
    @ObservationIgnored var log: (String) -> Void = { _ in }

    private let clock: () -> Date
    @ObservationIgnored private var engine: (any UpdateEngine)?
    @ObservationIgnored private var install: (() -> Void)?
    @ObservationIgnored private var relaunch: (() -> Void)?
    @ObservationIgnored private var installRequested = false
    @ObservationIgnored private var lastInstall: Date?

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
        let fresh = !isStarted
        guard start(force: true), let engine, fresh || engine.canCheckForUpdates else { return }
        engine.checkForUpdates()
        refresh()
    }

    func installPendingNow() {
        guard install != nil || relaunch != nil else { return }
        installRequested = true
        lastInstall = nil
        proceedIfSafe()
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
        log("update \(version) downloaded and verified, waiting for a safe moment")
        return true
    }

    func postponeRelaunch(version: String, relaunch: @escaping () -> Void) -> Bool {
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
        if let relaunch {
            let wait = currentWait(requested: true)
            if waitingFor != wait { waitingFor = wait }
            guard wait == nil else { return }
            self.relaunch = nil
            waitingFor = nil
            relaunch()
            return
        }
        guard let install else {
            if waitingFor != nil { waitingFor = nil }
            return
        }
        let wait =
            consent == .automatic || installRequested
            ? currentWait(requested: installRequested) : .restartChoice
        if waitingFor != wait { waitingFor = wait }
        guard wait == nil else { return }
        let now = clock()
        if let lastInstall, now >= lastInstall, now.timeIntervalSince(lastInstall) < Self.retryGap {
            return
        }
        lastInstall = now
        log("installing update \(pendingVersion ?? "") now")
        install()
    }
}
