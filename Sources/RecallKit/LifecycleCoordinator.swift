import Foundation
import RecallCore

@MainActor
public final class LifecycleCoordinator {
    public static let probesBeforeUnlock = 2

    public let gate: AwayGate
    public let control: RecordingControl
    public var sources: LiveSources? {
        didSet { publish() }
    }
    public var visualRecordAllowed = true {
        didSet { publish() }
    }
    public var onChange: (LifecycleStatus) -> Void = { _ in }
    public private(set) var asleep = false
    public private(set) var running = false
    public private(set) var status: LifecycleStatus

    private let now: () -> Date
    private var probe: () -> SessionProbe = { .unknown }
    private var systemSource: (any SystemStateSource)?
    private var tail: Task<Void, Never>?
    private var unlockedProbes = 0

    public init(gate: AwayGate, control: RecordingControl, now: @escaping () -> Date = Date.init) {
        self.gate = gate
        self.control = control
        self.now = now
        status = LifecycleStatus(
            subsystems: SubsystemStates.derive(
                running: false,
                asleep: false,
                away: [],
                control: RecordingState(),
                visualRecordAllowed: true
            )
        )
    }

    public func attach(_ source: any SystemStateSource) {
        systemSource = source
        probe = { [weak source] in source?.probe() ?? .unknown }
        source.start { [weak self] event, acknowledge in
            self?.handle(event, origin: .system, acknowledge: acknowledge)
        }
    }

    public func detach() {
        systemSource?.stop()
        systemSource = nil
    }

    public func currentProbe() -> SessionProbe {
        probe()
    }

    @discardableResult
    public func enqueue(_ work: @escaping @Sendable (LiveSources) async -> Void) -> Task<Void, Never>? {
        guard let sources else { return nil }
        let previous = tail
        let task = Task {
            await previous?.value
            await work(sources)
        }
        tail = task
        return task
    }

    public func idle() async {
        var seen: Task<Void, Never>?
        while let current = tail, current != seen {
            await current.value
            seen = current
        }
    }

    public func startSources() {
        guard sources != nil, !running, !asleep else { return }
        lockWins()
        running = true
        enqueue { [control] in await $0.start(control: control) }
        publish()
    }

    public func stopSources() {
        guard running else { return }
        running = false
        enqueue { await $0.stop() }
        publish()
    }

    public func forgetSources() {
        running = false
        sources = nil
    }

    public func handle(
        _ event: SystemEvent,
        origin: TransitionOrigin = .system,
        acknowledge: SleepAcknowledgement? = nil
    ) {
        var outcome = "handled"
        switch event {
        case .sleep:
            outcome = goToSleep()
            let last = tail
            if let acknowledge {
                Task {
                    await last?.value
                    acknowledge()
                }
            }
        case .wake:
            outcome = wakeUp()
        case .lock:
            setAway(origin == .simulated ? .simulatedLock : .screenLocked, true)
            endCallMode(because: "the screen locked")
        case .unlock:
            setAway(origin == .simulated ? .simulatedLock : .screenLocked, false)
        case .displaySleep:
            setAway(.displayAsleep, true)
        case .displayWake:
            setAway(.displayAsleep, false)
        case .screensaverStart:
            setAway(.screensaver, true)
        case .screensaverStop:
            setAway(.screensaver, false)
        case .sessionResign:
            setAway(.otherUser, true)
            endCallMode(because: "another user took over the screen")
        case .sessionActive:
            setAway(.otherUser, false)
        case .powerAdapter:
            status.power = "power adapter"
        case .powerBattery:
            status.power = "battery"
        }
        status.lastTransition = event
        status.origin = origin
        status.at = now()
        status.outcome = outcome
        publish()
    }

    public func handleSimulation(_ request: SimulationRequest, refusal: String?) {
        if let refusal {
            answer(request, refused: refusal)
            return
        }
        guard let event = SystemEvent(rawValue: request.event),
            SystemEvent.simulatable.contains(event)
        else {
            answer(request, refused: "unknown transition \(request.event)")
            return
        }
        handle(event, origin: .simulated)
        let last = tail
        Task {
            await last?.value
            self.answer(request, refused: nil)
        }
    }

    public func reconcile() {
        guard !asleep else { return }
        let seen = probe()
        if seen.screenLocked || !seen.onConsole {
            unlockedProbes = 0
            lockWins(seen)
            return
        }
        guard gate.contains(.screenLocked) || gate.contains(.otherUser) else { return }
        unlockedProbes += 1
        guard unlockedProbes >= Self.probesBeforeUnlock else { return }
        unlockedProbes = 0
        setAway(.screenLocked, false)
        setAway(.otherUser, false)
        status.note = "the screen was unlocked without a notice, so capture resumed"
        publish()
    }

    private func goToSleep() -> String {
        guard !asleep else { return "ignored: already asleep" }
        asleep = true
        if running {
            running = false
            enqueue { await $0.stop() }
        }
        return "handled"
    }

    private func wakeUp() -> String {
        let outcome = asleep ? "handled" : "ignored: already awake"
        asleep = false
        lockWins()
        if sources != nil, !running {
            running = true
            enqueue { [control] in await $0.start(control: control) }
        }
        return outcome
    }

    private func lockWins(_ seen: SessionProbe? = nil) {
        let seen = seen ?? probe()
        if seen.screenLocked {
            setAway(.screenLocked, true)
        }
        if !seen.onConsole {
            setAway(.otherUser, true)
        }
    }

    private func setAway(_ reason: AwayReason, _ active: Bool) {
        guard gate.set(reason, active: active), running, !asleep else { return }
        enqueue { [control] in await $0.apply(control.currentOrPaused()) }
    }

    private func endCallMode(because why: String) {
        guard (try? control.read())?.callMode == true else { return }
        do {
            try control.update { $0.callMode = false }
            status.note = "call mode turned off because \(why)"
        } catch {
            status.note = "call mode could not be turned off: \(error)"
        }
    }

    private func answer(_ request: SimulationRequest, refused: String?) {
        status.handledRequestAt = request.requestedAt
        status.refusedRequest = refused.map { "\(request.event): \($0)" }
        publish()
    }

    private func publish() {
        status.asleep = asleep
        status.away = gate.activeReasons.map(\.rawValue)
        status.subsystems = SubsystemStates.derive(
            running: running,
            asleep: asleep,
            away: gate.activeReasons,
            control: control.currentOrPaused(),
            visualRecordAllowed: visualRecordAllowed
        )
        onChange(status)
    }
}
