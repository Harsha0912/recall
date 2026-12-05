import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

private let throwaway = URL(fileURLWithPath: "/tmp/recall-throwaway-copy")
private let home = URL(fileURLWithPath: "/Users/someone/Recall")
private let hooksOn = [
    "RECALL_TEST_HOOKS": "1", "RECALL_KEYCHAIN_SERVICE": "io.github.harsha0912.recall.verify",
]

@Test func testHooksAreRefusedWithoutTheVariable() {
    let refusal = TestHooks.refusal(
        environment: ["RECALL_KEYCHAIN_SERVICE": "io.github.harsha0912.recall.verify"],
        dataDirectory: throwaway,
        defaultDirectory: home
    )
    #expect(refusal?.hasPrefix("test hooks are off. Set RECALL_TEST_HOOKS=1") == true)
}

@Test func testHooksAreRefusedOnTheDefaultDataFolder() {
    let refusal = TestHooks.refusal(
        environment: hooksOn,
        dataDirectory: home.appendingPathComponent("."),
        defaultDirectory: home
    )
    #expect(refusal?.contains("never run on the default data folder") == true)
}

@Test func testHooksAreRefusedOnTheDefaultKeychainService() {
    let refusal = TestHooks.refusal(
        environment: ["RECALL_TEST_HOOKS": "1"],
        dataDirectory: throwaway,
        defaultDirectory: home
    )
    #expect(refusal?.contains("default Keychain service") == true)
}

@Test func testHooksRunOnAThrowawayFolderWithTheVariable() {
    #expect(
        TestHooks.refusal(environment: hooksOn, dataDirectory: throwaway, defaultDirectory: home)
            == nil
    )
}

@MainActor
@Test func aRefusedSimulationChangesNothingAndIsAnswered() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    let request = SimulationRequest(event: "sleep", requestedAt: Date(timeIntervalSince1970: 10))

    rig.coordinator.handleSimulation(request, refusal: "test hooks are off")
    await rig.coordinator.idle()

    #expect(!rig.coordinator.asleep)
    #expect(await rig.source.count("stop") == 0)
    #expect(rig.coordinator.status.handledRequestAt == request.requestedAt)
    #expect(rig.coordinator.status.refusedRequest == "sleep: test hooks are off")
    await rig.finish()
}

@MainActor
@Test func aSimulatedLockIsAnsweredAfterSourcesFollowAndSurvivesARealProbe() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    let request = SimulationRequest(event: "lock", requestedAt: Date(timeIntervalSince1970: 20))

    rig.coordinator.handleSimulation(request, refusal: nil)
    await rig.coordinator.idle()
    for _ in 0..<3 {
        rig.coordinator.reconcile()
    }
    await rig.coordinator.idle()

    #expect(rig.coordinator.status.away == ["screen locked (simulated)"])
    #expect(rig.coordinator.status.origin == "simulated")
    #expect(await rig.source.lastApplied?.isAway == true)
    #expect(rig.coordinator.status.refusedRequest == nil)
    await rig.finish()
}

@MainActor
@Test func aRequestLeftInControlFromBeforeLaunchIsNotReplayed() async throws {
    let old = SimulationRequest(event: "sleep", requestedAt: Date(timeIntervalSince1970: 30))
    let rig = try LifecycleRig { try $0.update { $0.simulation = old } }
    await rig.started()

    rig.coordinator.handleSimulation(old, refusal: nil)
    await rig.coordinator.idle()

    #expect(!rig.coordinator.asleep)
    #expect(rig.coordinator.status.handledRequestAt == nil)
    await rig.finish()
}

@MainActor
@Test func anUnknownSimulatedTransitionIsRefused() async throws {
    let rig = try LifecycleRig()
    let request = SimulationRequest(
        event: "power-battery",
        requestedAt: Date(timeIntervalSince1970: 40)
    )

    rig.coordinator.handleSimulation(request, refusal: nil)

    #expect(
        rig.coordinator.status.refusedRequest == "power-battery: unknown transition power-battery"
    )
    await rig.finish()
}

@Test func simulatingWithoutARunningAppSaysSo() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-simulate-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }

    let outcome = try SimulationSender(dataDirectory: folder).send(.sleep, timeout: 0)

    #expect(outcome == .appNotRunning)
}

private struct KeychainLocked: Error {}

@Test func startupRetriesWhileTheKeychainIsLockedThenOpens() async throws {
    let waits = WaitLog()
    let retry = StartupRetry(delays: [2, 4, 8]) { await waits.add($0) }
    let attempts = WaitLog()

    let value = try await retry.run { _ in
        await attempts.add(0)
        if await attempts.count < 3 { throw StorageError.keychain(status: -25308) }
        return "open"
    }

    #expect(value == "open")
    #expect(await waits.values == [2, 4])
}

@Test func startupGivesUpOnAnErrorThatIsNotAboutTheKeychainBeingLocked() async {
    let waits = WaitLog()
    let retry = StartupRetry(delays: [2, 4]) { await waits.add($0) }

    await #expect(throws: StorageError.self) {
        try await retry.run { _ async throws -> String in throw StorageError.wrongKey }
    }
    #expect(await waits.values.isEmpty)
}

@Test func startupStopsRetryingAfterTheLastDelay() async {
    let waits = WaitLog()
    let gaveUp = WaitLog()
    let retry = StartupRetry(delays: [1, 1]) { await waits.add($0) }

    await #expect(throws: StorageError.self) {
        try await retry.run(onGiveUp: { _ in await gaveUp.add(0) }) {
            _ async throws -> String in
            throw StorageError.keychain(status: -25308)
        }
    }
    #expect(await waits.values == [1, 1])
    #expect(await gaveUp.count == 1)
}

@Test func onlyTheFirstStartupTryMayShowAKeychainDialog() async throws {
    let retry = StartupRetry(delays: [1, 1]) { _ in }
    let tries = InteractionLog()

    _ = try await retry.run { interactive in
        let count = await tries.add(interactive)
        if count < 3 { throw StorageError.keychain(status: -25308) }
        return "open"
    }

    #expect(await tries.values == [true, false, false])
}

actor InteractionLog {
    private(set) var values: [Bool] = []
    func add(_ value: Bool) -> Int {
        values.append(value)
        return values.count
    }
}

actor WaitLog {
    private(set) var values: [TimeInterval] = []
    var count: Int { values.count }
    func add(_ value: TimeInterval) { values.append(value) }
}

private actor StoppableIndexer: CaptureSource {
    nonisolated let name = "Meaning index"
    private(set) var running = false
    func start() async throws { running = true }
    func stop() async { running = false }
    func apply(_ state: RecordingState) async {}
    func statusLine() async -> String { running ? "indexing" : "stopped" }
}

@Test func theIndexerStopsWhileAwayAndStartsAgainOnReturn() async throws {
    let gate = AwayGate()
    let indexer = StoppableIndexer()
    let source = AwayStoppingSource(wrapping: indexer, gate: gate)
    try await source.start()
    #expect(await indexer.running)

    gate.set(.screenLocked, active: true)
    await source.apply(RecordingState())
    #expect(await !indexer.running)
    #expect(await source.statusLine() == "stopped while away, model memory released")

    gate.set(.screenLocked, active: false)
    await source.apply(RecordingState())
    #expect(await indexer.running)

    await source.stop()
    #expect(await !indexer.running)
}

@Test func theIndexerDoesNotStartWhenItIsStartedWhileAway() async throws {
    let gate = AwayGate()
    gate.set(.screensaver, active: true)
    let indexer = StoppableIndexer()
    let source = AwayStoppingSource(wrapping: indexer, gate: gate)

    try await source.start()

    #expect(await !indexer.running)
}

@Test func theIndexerKeepsRunningWhileOnlyTheDisplaySleeps() async throws {
    let gate = AwayGate()
    let indexer = StoppableIndexer()
    let source = AwayStoppingSource(wrapping: indexer, gate: gate)
    try await source.start()

    gate.set(.displayAsleep, active: true)
    await source.apply(RecordingState())

    #expect(await indexer.running)
    await source.stop()
}
