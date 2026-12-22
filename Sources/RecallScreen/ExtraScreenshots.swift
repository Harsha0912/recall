import CoreGraphics
import Foundation
import ScreenCaptureKit
import os

final class ExtraScreenshots: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case newFilter, ownWindow
    }

    struct Count: Sendable {
        var taken: @Sendable (Kind) -> Int
        var save: @Sendable (Kind, Int) -> Void

        static let thisInstallation = Count(
            taken: { UserDefaults.standard.integer(forKey: key($0)) },
            save: { UserDefaults.standard.set($1, forKey: key($0)) }
        )

        private static func key(_ kind: Kind) -> String {
            "extraScreenshots.\(kind.rawValue)"
        }
    }

    typealias Answer = @Sendable (_ worked: Bool) -> Void
    typealias Ask = @Sendable (@escaping Answer) -> Void

    static let mostOfEach = 20
    static let spacing: Duration = .seconds(10)
    static let headStart: Duration = .seconds(1)
    static let tooSlow: Duration = .seconds(2)
    static let mostSlow = 3

    private struct State {
        var taken: [Kind: Int]
        var isWaiting = false
        var lastAsked: ContinuousClock.Instant?
        var blockedAt: ContinuousClock.Instant?
        var slowInARow = 0

        func left(_ kind: Kind) -> Bool { taken[kind, default: 0] < ExtraScreenshots.mostOfEach }

        func isBlocked(checkedAt: ContinuousClock.Instant) -> Bool {
            blockedAt.map { checkedAt <= $0 } ?? false
        }

        func isReady(checkedAt: ContinuousClock.Instant, at time: ContinuousClock.Instant) -> Bool {
            !isWaiting && !isBlocked(checkedAt: checkedAt) && Kind.allCases.contains(where: left)
                && lastAsked.map { time - $0 >= ExtraScreenshots.spacing } ?? true
        }
    }

    private let state: OSAllocatedUnfairLock<State>
    private let times: ScreenshotTimes
    private let count: Count
    private let now: @Sendable () -> ContinuousClock.Instant

    init(
        times: ScreenshotTimes,
        count: Count,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.times = times
        self.count = count
        self.now = now
        let taken = Dictionary(uniqueKeysWithValues: Kind.allCases.map { ($0, count.taken($0)) })
        state = OSAllocatedUnfairLock(initialState: State(taken: taken))
    }

    func waitForNextCheck() {
        let time = now()
        state.withLock { $0.blockedAt = time }
    }

    func during(
        checkFrom checkedAt: ContinuousClock.Instant,
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        kind: @Sendable () -> Kind?,
        ask: @Sendable (Kind) -> Ask?
    ) async {
        guard state.withLock({ state in Kind.allCases.contains(where: state.left) }) else { return }
        do { try await sleep(Self.headStart) } catch { return }
        let time = now()
        guard isRunning, state.withLock({ $0.isReady(checkedAt: checkedAt, at: time) }),
            let wanted = kind(), let ask = ask(wanted), reserve(wanted, checkedAt: checkedAt)
        else { return }
        guard isRunning, kind() == wanted, let taken = confirm(wanted, checkedAt: checkedAt) else {
            return release()
        }
        count.save(wanted, taken)
        let request = times.asked(wanted)
        ask { [self] worked in
            times.answered(request, worked: worked)
            answered(after: times.wait(for: request))
        }
    }

    private var isRunning: Bool { !Task.isCancelled && times.isChanging }

    private func reserve(_ kind: Kind, checkedAt: ContinuousClock.Instant) -> Bool {
        let time = now()
        return state.withLock { state in
            guard state.left(kind), state.isReady(checkedAt: checkedAt, at: time) else {
                return false
            }
            state.isWaiting = true
            return true
        }
    }

    private func confirm(_ kind: Kind, checkedAt: ContinuousClock.Instant) -> Int? {
        let time = now()
        return state.withLock { state in
            guard !state.isBlocked(checkedAt: checkedAt) else { return nil }
            let taken = state.taken[kind, default: 0] + 1
            state.taken[kind] = taken
            state.lastAsked = time
            return taken
        }
    }

    private func release() {
        state.withLock { $0.isWaiting = false }
    }

    private func answered(after wait: Duration) {
        let isOver = state.withLock { state in
            state.isWaiting = false
            state.slowInARow = wait >= Self.tooSlow ? state.slowInARow + 1 : 0
            guard state.slowInARow > Self.mostSlow else { return false }
            for kind in Kind.allCases { state.taken[kind] = Self.mostOfEach }
            return true
        }
        guard isOver else { return }
        for kind in Kind.allCases { count.save(kind, Self.mostOfEach) }
    }
}

extension FrameFlow {
    nonisolated func extraScreenshot(
        on displayID: UInt32,
        checkedAt: ContinuousClock.Instant,
        isAway: Bool
    ) -> ExtraScreenshots.Kind? {
        guard !isAway, held.accepts(from: clock(), checkedFrom: checkedAt),
            let ticket = gate.ticket(on: displayID), ticket.visibility == .eligible
        else { return nil }
        return ticket.ownWindow == nil ? .newFilter : .ownWindow
    }

    nonisolated func approvedOwnWindow(in plan: CaptureFilterPlan) -> UInt32? {
        plan.ownWindows.first { gate.isApprovedNow($0.key, as: $0.value) }?.key
    }

    nonisolated func timingExtraScreenshot(
        on displayID: UInt32,
        checkedAt: ContinuousClock.Instant,
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        isAway: @escaping @Sendable () -> Bool,
        ask: @escaping @Sendable (ExtraScreenshots.Kind) -> ExtraScreenshots.Ask?,
        update: @Sendable () async -> Bool
    ) async -> Bool {
        guard let extras = ledger.extras else { return await update() }
        let extra = Task {
            await extras.during(
                checkFrom: checkedAt,
                sleep: sleep,
                kind: {
                    self.extraScreenshot(on: displayID, checkedAt: checkedAt, isAway: isAway())
                },
                ask: ask
            )
        }
        defer { extra.cancel() }
        return await update()
    }
}

extension ExtraScreenshots {
    static func ask(_ filter: SCContentFilter, _ configuration: SCStreamConfiguration) -> Ask {
        nonisolated(unsafe) let filter = filter
        nonisolated(unsafe) let configuration = configuration
        return { answer in
            SCScreenshotManager.captureSampleBuffer(
                contentFilter: filter,
                configuration: configuration
            ) { sampleBuffer, error in
                answer(error == nil && sampleBuffer != nil)
            }
        }
    }

    static func ask(
        _ kind: Kind,
        display: SCDisplay?,
        filter: SCContentFilter,
        ownWindow: SCWindow?,
        settings: FrameSourceSettings
    ) -> Ask? {
        switch kind {
        case .newFilter:
            guard let display else { return nil }
            let scale = Double(filter.pointPixelScale) * settings.resolutionScale
            return ask(
                filter,
                DisplayStream.configuration(
                    width: Int(Double(display.width) * scale),
                    height: Int(Double(display.height) * scale),
                    settings: settings
                )
            )
        case .ownWindow:
            guard let ownWindow else { return nil }
            let alone = SCContentFilter(desktopIndependentWindow: ownWindow)
            let scale = Double(alone.pointPixelScale)
            let configuration = DisplayStream.configuration(
                width: Int(ownWindow.frame.width * scale),
                height: Int(ownWindow.frame.height * scale),
                settings: settings
            )
            configuration.ignoreShadowsSingleWindow = true
            if #available(macOS 14.2, *) { configuration.includeChildWindows = false }
            return ask(alone, configuration)
        }
    }
}
