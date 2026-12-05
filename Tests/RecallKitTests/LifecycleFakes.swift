import Foundation
import RecallCore
import RecallKit

actor LifecycleSource: CaptureSource {
    nonisolated let name = "Fake"
    private(set) var events: [String] = []
    private(set) var lastApplied: RecordingState?
    private var stopEntered: CheckedContinuation<Void, Never>?
    private var stopRelease: CheckedContinuation<Void, Never>?
    private var holdsStop = false
    private var stopWasEntered = false

    func start() async throws { events.append("start") }

    func stop() async {
        events.append("stop")
        guard holdsStop else { return }
        stopWasEntered = true
        stopEntered?.resume()
        stopEntered = nil
        await withCheckedContinuation { stopRelease = $0 }
    }

    func apply(_ state: RecordingState) async {
        lastApplied = state
        events.append(state.isStopped ? "stopped" : "recording")
    }

    func statusLine() async -> String { "fine" }

    func holdNextStop() { holdsStop = true }

    func waitUntilStopIsEntered() async {
        guard !stopWasEntered else { return }
        await withCheckedContinuation { stopEntered = $0 }
    }

    func releaseStop() {
        holdsStop = false
        stopRelease?.resume()
        stopRelease = nil
    }

    func count(_ event: String) -> Int { events.filter { $0 == event }.count }
}

@MainActor
final class FakeSystem: SystemStateSource {
    var seen = SessionProbe.unknown
    private var deliver: ((SystemEvent, SleepAcknowledgement?) -> Void)?

    func start(deliver: @escaping @MainActor (SystemEvent, SleepAcknowledgement?) -> Void) {
        self.deliver = deliver
    }

    func stop() { deliver = nil }

    func probe() -> SessionProbe { seen }

    func send(_ event: SystemEvent, acknowledge: SleepAcknowledgement? = nil) {
        deliver?(event, acknowledge)
    }
}

final class ManualDeadline: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Void, Never>?
    private var fired = false

    func wait(_ seconds: TimeInterval) async throws {
        await withCheckedContinuation { continuation in
            let now = lock.withLock { () -> Bool in
                if fired { return true }
                waiting = continuation
                return false
            }
            if now { continuation.resume() }
        }
    }

    func fire() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            fired = true
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume()
    }
}

final class Signal: Sendable {
    let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() {
        (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    }

    func send() { continuation.yield() }

    func next() async {
        for await _ in stream { return }
    }
}

@MainActor
struct LifecycleRig {
    let folder: URL
    let gate = AwayGate()
    let control: RecordingControl
    let source = LifecycleSource()
    let system = FakeSystem()
    let deadline = ManualDeadline()
    let coordinator: LifecycleCoordinator

    init(setUp: (RecordingControl) throws -> Void = { _ in }) throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-lifecycle-tests-\(UUID().uuidString)")
        control = RecordingControl(dataDirectory: folder)
        try setUp(control)
        let deadline = deadline
        coordinator = LifecycleCoordinator(
            gate: gate,
            control: control,
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            wait: { try await deadline.wait($0) }
        )
        coordinator.sources = LiveSources(sources: [AwayAwareSource(wrapping: source, gate: gate)])
        coordinator.attach(system)
    }

    func started() async {
        coordinator.startSources()
        await coordinator.idle()
    }

    func send(_ event: SystemEvent, acknowledge: SleepAcknowledgement? = nil) async {
        system.send(event, acknowledge: acknowledge)
        await coordinator.idle()
    }

    func finish() async {
        deadline.fire()
        coordinator.stopSources()
        await coordinator.idle()
        try? FileManager.default.removeItem(at: folder)
    }
}
