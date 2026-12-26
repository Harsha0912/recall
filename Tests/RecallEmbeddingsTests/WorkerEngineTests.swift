import Foundation
import RecallTestSupport
import Testing
import os

@testable import RecallEmbeddings

@Test func theWorkerEngineReturnsOneVectorPerTextInOrder() async throws {
    let worker = try FakeWorkerScript()
    let engine = worker.engine()

    let vectors = try await engine.embed(["first", "second", "third"], as: .document)

    #expect(vectors == [[0.6, 0.8], [0.6, 0.8], [0.6, 0.8]])
    #expect(worker.launches() == 1)
    await engine.stop()
}

@Test func aCrashedWorkerIsReportedAsAnErrorAndTheNextCallStartsAFreshOne() async throws {
    let worker = try FakeWorkerScript()
    let engine = worker.engine()

    await #expect(throws: EmbeddingWorkerError.crashed(signal: SIGKILL)) {
        try await engine.embed(["fine", FakeWorkerScript.crashMarker], as: .document)
    }
    let after = try await engine.embed(["still works"], as: .document)

    #expect(after == [[0.6, 0.8]])
    #expect(worker.launches() == 2)
    await engine.stop()
}

@Test func anErrorReplyFailsTheCallButKeepsTheWorker() async throws {
    let worker = try FakeWorkerScript()
    let engine = worker.engine()

    await #expect(throws: EmbeddingWorkerError.failed("the model refused")) {
        try await engine.embed([FakeWorkerScript.failMarker], as: .document)
    }
    _ = try await engine.embed(["next"], as: .document)

    #expect(worker.launches() == 1)
    await engine.stop()
}

@Test func aWorkerThatNeverAnswersIsKilledAfterTheTimeout() async throws {
    let worker = try FakeWorkerScript()
    let engine = worker.engine(requestTimeout: .milliseconds(300))

    await #expect(throws: EmbeddingWorkerError.timedOut(seconds: 0)) {
        try await engine.embed([FakeWorkerScript.hangMarker], as: .document)
    }
    #expect(try await engine.embed(["next"], as: .document).count == 1)
    await engine.stop()
}

@Test func aWorkerThatClosesItsInputButKeepsRunningTimesOut() async throws {
    let worker = try FakeWorkerScript(
        body: """
            read -r line
            exec 0<&-
            echo '{"ready":true,"model":"fake-worker"}'
            read -r release < "$0.gate"
            """
    )
    defer { try? FileManager.default.removeItem(at: worker.folder) }
    let gate = worker.executable.path + ".gate"
    try #require(mkfifo(gate, 0o600) == 0)
    let holder = open(gate, O_RDWR | O_CLOEXEC)
    try #require(holder >= 0)
    defer { close(holder) }
    let engine = worker.engine(requestTimeout: .milliseconds(300))

    await #expect(throws: EmbeddingWorkerError.timedOut(seconds: 0)) {
        try await engine.embed(["text"], as: .document)
    }

    await engine.stop()
}

@Test func aWorkerThatClosesOutputCannotHoldTheIndexerUntilItsTimeout() async throws {
    let worker = try FakeWorkerScript()
    defer { try? FileManager.default.removeItem(at: worker.folder) }
    let engine = worker.engine(requestTimeout: .seconds(4))
    let failure = EmbeddingWorkerError.failed("Worker output closed without an exit status")
    await #expect(throws: failure) {
        try await engine.embed([FakeWorkerScript.closeOutputMarker], as: .document)
    }
    #expect(await engine.workerProcessIdentifier == nil)
    #expect(try await engine.embed(["next"], as: .document) == [[0.6, 0.8]])
    #expect(worker.launches() == 2)
    await engine.stop()
}

@Test func aWorkerThatClosesItsInputWhileExitingReportsItsStatus() async throws {
    let worker = try FakeWorkerScript(
        body: """
            read -r line
            exec 0<&-
            echo '{"ready":true,"model":"fake-worker"}'
            exit 3
            """
    )
    defer { try? FileManager.default.removeItem(at: worker.folder) }
    let engine = worker.engine()

    await #expect(throws: EmbeddingWorkerError.exited(status: 3)) {
        try await engine.embed(["text"], as: .document)
    }
    #expect(await engine.workerProcessIdentifier == nil)
}

@Test func aWorkerThatQuitsBeforeItIsReadyFailsPrepare() async throws {
    let worker = try FakeWorkerScript(body: "exit 3\n")
    let engine = worker.engine()

    await #expect(throws: EmbeddingWorkerError.exited(status: 3)) {
        try await engine.prepare()
    }
}

@Test func aMissingWorkerCannotStart() async throws {
    let engine = WorkerEmbeddingEngine(
        modelID: "missing",
        dimensions: 2,
        maxCharacters: 200,
        launch: EmbeddingWorkerLaunch(executable: temporaryFolder().appendingPathComponent("none"))
    )

    await #expect(throws: EmbeddingWorkerError.self) {
        try await engine.prepare()
    }
}

@Test func concurrentCallsToOneWorkerEachGetTheirOwnVectors() async throws {
    let worker = try FakeWorkerScript()
    let engine = worker.engine()

    let counts = try await withThrowingTaskGroup(of: Int.self) { group in
        for index in 0..<8 {
            group.addTask { try await engine.embed(["text \(index)", "more"], as: .query).count }
        }
        return try await group.reduce(0, +)
    }

    #expect(counts == 16)
    #expect(worker.launches() == 1)
    await engine.stop()
}

@Test func theWorkerGetsOnlyTheModelFolderAndHomeFromTheEnvironment() {
    let launch = EmbeddingWorkerLaunch.recallIndexWorker(
        executable: URL(fileURLWithPath: "/Applications/Recall.app/Contents/MacOS/recall"),
        tier: .heavy,
        parentEnvironment: [
            "HOME": "/Users/someone",
            "RECALL_MODELS_DIR": "/tmp/models",
            "RECALL_DATA_DIR": "/tmp/data",
            "RECALL_KEYCHAIN_SERVICE": "throwaway",
            "PATH": "/usr/bin",
        ]
    )

    #expect(launch.arguments == ["index", "worker", "--tier", "heavy"])
    #expect(launch.environment == ["HOME": "/Users/someone", "RECALL_MODELS_DIR": "/tmp/models"])
}

@Test func theWorkerIsTheRecallProgramBesideTheCurrentOne() throws {
    let folder = temporaryFolder()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let app = folder.appendingPathComponent("RecallApp")
    #expect(EmbeddingWorkerLaunch.recallBeside(app) == nil)

    let recall = folder.appendingPathComponent("recall")
    try "#!/bin/sh\n".write(to: recall, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: recall.path)

    #expect(EmbeddingWorkerLaunch.recallBeside(app)?.lastPathComponent == "recall")
}

private let patience = Duration.seconds(300)

private struct GatedWorker {
    let script: FakeWorkerScript
    let gate: Int32
    let log: URL

    init() throws {
        script = try FakeWorkerScript(
            body: """
                while IFS= read -r line; do
                  case "$line" in
                    *'"text"'*)
                      echo "$line" >> "$0.texts"
                      read -r release < "$0.gate"
                      echo '{"vector":[0.6,0.8]}' ;;
                    *) echo '{"ready":true,"model":"fake-worker"}' ;;
                  esac
                done
                """
        )
        let path = script.executable.path + ".gate"
        try #require(mkfifo(path, 0o600) == 0)
        gate = open(path, O_RDWR | O_CLOEXEC)
        try #require(gate >= 0)
        log = URL(fileURLWithPath: script.executable.path + ".texts")
    }

    func engine(quietLimit: Duration? = nil) -> WorkerEmbeddingEngine {
        script.engine(requestTimeout: patience, quietLimit: quietLimit)
    }

    func release(_ count: Int) {
        for _ in 0..<count { _ = write(gate, "\n", 1) }
    }

    func texts() -> [String] {
        let lines = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return lines.split(separator: "\n").compactMap { line in
            ["first", "second", "third", "question"].first { line.contains($0) }
        }
    }

    func close() {
        Darwin.close(gate)
        try? FileManager.default.removeItem(at: script.folder)
    }
}

private func until(_ ready: () async -> Bool) async throws {
    let end = ContinuousClock.now + patience
    while await !ready() {
        try #require(ContinuousClock.now < end)
        try await Task.sleep(for: .milliseconds(5))
    }
}

@Test func aSearchGetsItsTurnBeforeTheRestOfABatch() async throws {
    let worker = try GatedWorker()
    defer { worker.close() }
    let engine = worker.engine()

    async let batch = engine.embed(["first", "second", "third"], as: .document)
    try await until { worker.texts() == ["first"] }
    async let search = engine.embed(["question"], as: .query)
    try await until { await engine.callsWaiting == 1 }
    worker.release(4)

    #expect(try await search.count == 1)
    #expect(try await batch == [[0.6, 0.8], [0.6, 0.8], [0.6, 0.8]])
    #expect(worker.texts() == ["first", "question", "second", "third"])
    #expect(worker.script.launches() == 1)
    await (engine as any EmbeddingEngine).stop()
}

@Test func aCancelledCallThatWasWaitingNeverReachesTheWorker() async throws {
    let worker = try GatedWorker()
    defer { worker.close() }
    let engine = worker.engine()

    async let first = engine.embed(["first"], as: .document)
    try await until { worker.texts() == ["first"] }
    let waiting = Task { try await engine.embed(["second"], as: .document) }
    try await until { await engine.callsWaiting == 1 }
    waiting.cancel()
    worker.release(2)

    #expect(try await first.count == 1)
    await #expect(throws: CancellationError.self) { try await waiting.value }
    #expect(worker.texts() == ["first"])
    await (engine as any EmbeddingEngine).stop()
}

@Test func stoppingWhileABatchWaitsDoesNotStartTheWorkerAgain() async throws {
    let worker = try GatedWorker()
    defer { worker.close() }
    let engine = worker.engine()

    let search = Task { try await engine.embed(["question"], as: .query) }
    try await until { worker.texts() == ["question"] }
    let batch = Task { try await engine.embed(["first", "second"], as: .document) }
    try await until { await engine.callsWaiting == 1 }
    batch.cancel()
    await (engine as any EmbeddingEngine).stop()

    await #expect(throws: (any Error).self) { try await search.value }
    worker.release(3)
    await #expect(throws: CancellationError.self) { try await batch.value }
    #expect(worker.script.launches() == 1)
    #expect(await engine.workerProcessIdentifier == nil)
}

@Test func eachTextKeepsItsOwnVectorWhenCallsTakeTurns() async throws {
    let script = try FakeWorkerScript(
        body: """
            while IFS= read -r line; do
              case "$line" in
                *'"text"'*)
                  number=${line#*number-}
                  number=${number%%-*}
                  echo "{\\"vector\\":[$number,1]}" ;;
                *) echo '{"ready":true,"model":"fake-worker"}' ;;
              esac
            done
            """
    )
    defer { try? FileManager.default.removeItem(at: script.folder) }
    let engine = script.engine(requestTimeout: patience)

    try await withThrowingTaskGroup(of: Void.self) { group in
        for caller in 0..<4 {
            group.addTask {
                let numbers = (0..<12).map { caller * 100 + $0 }
                let vectors = try await engine.embed(
                    numbers.map { "number-\($0)-" },
                    as: .document
                )
                #expect(vectors == numbers.map { [Float($0), 1] })
            }
        }
        try await group.waitForAll()
    }

    #expect(script.launches() == 1)
    await (engine as any EmbeddingEngine).stop()
}

private final class Gate: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    var isOpen: Bool { state.withLock { $0 } }

    func open() { state.withLock { $0 = true } }

    func openedFirst() -> Bool {
        state.withLock { isOpen in
            defer { isOpen = true }
            return !isOpen
        }
    }
}

@Test func aQuietWorkerIsLetGoAndTheNextCallGetsAFreshOne() async throws {
    let worker = try FakeWorkerScript()
    defer { try? FileManager.default.removeItem(at: worker.folder) }
    let engine = worker.engine(requestTimeout: patience, quietLimit: .milliseconds(20))
    let gate = Gate()
    await engine.onLettingGo { try? await until { gate.isOpen } }

    _ = try await engine.embed(["first"], as: .query)
    let first = try #require(await engine.workerProcessIdentifier)
    gate.open()

    try await until { await engine.workerProcessIdentifier == nil }
    try await until { kill(first, 0) != 0 && errno == ESRCH }
    #expect(try await engine.embed(["next"], as: .query) == [[0.6, 0.8]])
    #expect(worker.launches() == 2)
    await engine.stop()
}

@Test func aCallLongerThanTheQuietLimitKeepsItsWorker() async throws {
    let worker = try FakeWorkerScript(
        body: """
            while IFS= read -r line; do
              case "$line" in
                *'"text"'*) sleep 1; echo '{"vector":[0.6,0.8]}' ;;
                *) echo '{"ready":true,"model":"fake-worker"}' ;;
              esac
            done
            """
    )
    defer { try? FileManager.default.removeItem(at: worker.folder) }
    let engine = worker.engine(requestTimeout: patience, quietLimit: .milliseconds(20))

    #expect(try await engine.embed(["slow", "slow"], as: .query).count == 2)

    #expect(worker.launches() == 1)
    await engine.stop()
}

@Test func aCallThatArrivesWhileItsWorkerIsEndingKeepsThatWorker() async throws {
    let worker = try FakeWorkerScript()
    defer { try? FileManager.default.removeItem(at: worker.folder) }
    let engine = worker.engine(requestTimeout: patience, quietLimit: .milliseconds(20))
    let ending = Gate()
    let late = OSAllocatedUnfairLock<Task<[[Float]], any Error>?>(initialState: nil)
    await engine.onLettingGo { [weak engine] in
        guard let engine, ending.openedFirst() else { return }
        let call = Task { try await engine.embed(["late"], as: .query) }
        await Task.detached {
            try? await until { await engine.callsWaiting == 1 }
        }.value
        late.withLock { $0 = call }
    }

    _ = try await engine.embed(["first"], as: .query)
    try await until { late.withLock { $0 != nil } }
    let call = try #require(late.withLock { $0 })

    #expect(try await call.value == [[0.6, 0.8]])
    #expect(worker.launches() == 1)
    await engine.stop()
}

@Test func aShortCallThatEndsFirstLeavesTheWorkerToALongerOne() async throws {
    let worker = try GatedWorker()
    defer { worker.close() }
    let engine = worker.engine(quietLimit: .milliseconds(1))

    async let long = engine.embed(["first", "second", "third"], as: .document)
    try await until { worker.texts() == ["first"] }
    async let short = engine.embed(["question"], as: .query)
    try await until { await engine.callsWaiting == 1 }
    worker.release(2)
    #expect(try await short.count == 1)
    try await until { worker.texts() == ["first", "question", "second"] }
    try await Task.sleep(for: .milliseconds(500))
    worker.release(2)

    #expect(try await long.count == 3)
    #expect(worker.script.launches() == 1)
    await (engine as any EmbeddingEngine).stop()
}

@Test func callsAroundTheMomentAWorkerEndsAllGetTheirVectors() async throws {
    let worker = try FakeWorkerScript()
    defer { try? FileManager.default.removeItem(at: worker.folder) }
    let engine = worker.engine(requestTimeout: patience, quietLimit: .milliseconds(2))

    for round in 0..<40 {
        #expect(try await engine.embed(["round \(round)"], as: .query) == [[0.6, 0.8]])
        try await Task.sleep(for: .microseconds(round * 100))
    }
    await engine.stop()
}

@Test func twoCallsAtOnceAfterAQuietTimeShareOneFreshWorker() async throws {
    let gate = FileManager.default.temporaryDirectory
        .appendingPathComponent("worker-gate-\(UUID().uuidString)")
    try Data().write(to: gate)
    defer { try? FileManager.default.removeItem(at: gate) }
    let worker = try FakeWorkerScript(
        body: "while [ ! -e '\(gate.path)' ]; do sleep 0.05; done\n"
            + FakeWorkerScript.standardBody
    )
    defer { try? FileManager.default.removeItem(at: worker.folder) }
    let engine = worker.engine(requestTimeout: patience, quietLimit: .milliseconds(20))
    _ = try await engine.embed(["first"], as: .query)
    try await until { await engine.workerProcessIdentifier == nil }
    try FileManager.default.removeItem(at: gate)

    async let one = engine.embed(["one"], as: .query)
    async let two = engine.embed(["two"], as: .query)
    defer { try? Data().write(to: gate) }
    try await until { await engine.callsWaiting == 1 }
    try Data().write(to: gate)

    #expect(try await [one, two] == [[[0.6, 0.8]], [[0.6, 0.8]]])
    #expect(worker.launches() == 2)
    await engine.stop()
}

@Test func withoutAQuietLimitTheWorkerStays() async throws {
    let worker = try FakeWorkerScript()
    defer { try? FileManager.default.removeItem(at: worker.folder) }
    let engine = worker.engine()

    _ = try await engine.embed(["first"], as: .document)
    let first = await engine.workerProcessIdentifier
    try await Task.sleep(for: .milliseconds(400))

    #expect(first != nil)
    #expect(await engine.workerProcessIdentifier == first)
    await engine.stop()
}

@Test(arguments: [
    (#","model":"fake-worker""#, true), (#","model":"newer-model""#, false), ("", false),
])
func onlyAWorkerWithTheSameModelIsUsed(model: String, isUsed: Bool) async throws {
    let worker = try FakeWorkerScript(
        body: """
            while IFS= read -r line; do
              case "$line" in
                *'"text"'*) echo '{"vector":[0.6,0.8]}' ;;
                *) echo '{"ready":true\(model)}' ;;
              esac
            done
            """
    )
    defer { try? FileManager.default.removeItem(at: worker.folder) }
    let engine = worker.engine()

    if isUsed {
        #expect(try await engine.embed(["text"], as: .query) == [[0.6, 0.8]])
    } else {
        await #expect(throws: EmbeddingWorkerError.failed("the worker did not confirm the model")) {
            try await engine.embed(["text"], as: .query)
        }
        #expect(await engine.workerProcessIdentifier == nil)
    }
    await engine.stop()
}
