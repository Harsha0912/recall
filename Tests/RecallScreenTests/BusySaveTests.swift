import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing

@testable import RecallScreen
@testable import RecallStorage

private final class SaveGate: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var retries = 0
    private var isOpen = false

    var retrying: Bool { lock.withLock { retries > 0 } }

    func waitForRelease() {
        let mustWait = lock.withLock { () -> Bool in
            retries += 1
            return !isOpen
        }
        if mustWait { _ = release.wait(timeout: .now() + .seconds(longestWait)) }
    }

    func open() {
        lock.withLock { isOpen = true }
        release.signal()
    }
}

@Test func theRecorderAnswersWhileASegmentSaveWaitsForABusyDatabase() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-busy-save-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let keyStore = InMemoryKeyStore()
    let url = folder.appendingPathComponent("recall.db")
    let database = try RecallDatabase(databaseURL: url, keyStore: keyStore)
    let writer = try RecallDatabase(databaseURL: url, keyStore: keyStore)
    database.database.setBusyTimeout(milliseconds: 0)
    let key = DatabaseKey.random()
    let context = CaptureContext(
        config: RecallConfig(dataDirectory: folder),
        hardware: .heavy,
        database: database,
        mediaFiles: LazyMediaFiles {
            try EncryptedFileStore(
                dataDirectory: folder,
                key: key,
                playbackFolder: folder.appendingPathComponent("playback")
            )
        }
    )
    let gate = SaveGate()
    let source = FakeFrameSource()
    let frames = FrameRecorder(
        context: context,
        source: source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(1_000) },
        makeEncoder: makeHEVCEncoder,
        busyRetry: BusyRetry(attempts: 3) { gate.waitForRelease() }
    )
    try await frames.start()
    try writer.database.execute("BEGIN IMMEDIATE")

    await source.send(squareFrame(x: 0, at: 1))
    await source.send(squareFrame(x: 100, at: 400))
    try await waitUntil {
        let kept = await frames.frameCounts().kept
        return gate.retrying && kept == 2
    }
    #expect(gate.retrying)
    #expect(await frames.statusLine().contains("2 frames kept, 0 segments saved"))

    let stopping = Task { await frames.stop() }
    try await waitUntil { await source.stopCount == 1 }
    #expect(await source.stopCount == 1)
    #expect(await frames.statusLine() == "stopped")

    try writer.database.execute("COMMIT")
    gate.open()
    await stopping.value

    #expect(await frames.frameCounts().segmentsSaved == 2)
    let saved = try writer.video.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.startedAt) == [moment(1), moment(400)])
}
