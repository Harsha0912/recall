import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallKit

/// A source that only counts discard requests.
private actor DiscardCounter: CaptureSource {
    nonisolated let name = "Counter"
    private(set) var discards = 0
    func start() async throws {}
    func stop() async {}
    func apply(_ state: RecordingState) async {}
    func statusLine() async -> String { "fine" }
    func discardBuffered() async { discards += 1 }
}

private func tempFolder() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-discard-tests-\(UUID().uuidString)")
}

private func waitFor(_ condition: () async -> Bool) async throws {
    for _ in 0..<60 where !(await condition()) {
        try await Task.sleep(for: .milliseconds(50))
    }
}

@Test func aDiscardRequestInControlJSONReachesEverySourceOnce() async throws {
    let folder = tempFolder()
    let control = RecordingControl(dataDirectory: folder)
    // A request left over from before launch is not carried out again.
    try control.update { $0.discardBuffersRequestedAt = Date(timeIntervalSince1970: 100) }
    let counter = DiscardCounter()
    let confirmed = ConfirmedRequests()
    let live = LiveSources(sources: [counter]) { confirmed.add($0) }
    await live.start(control: control)

    let request = Date(timeIntervalSince1970: 200)
    try control.update { $0.discardBuffersRequestedAt = request }
    try await waitFor { confirmed.all == [request] }
    // Flipping a switch is not a new request.
    try control.update { $0.callMode = true }
    try await Task.sleep(for: .milliseconds(700))
    await live.stop()

    #expect(await counter.discards == 1)
    #expect(confirmed.all == [request])
}

@Test func deleteFromTheCLIWaitsForTheAppToConfirm() async throws {
    let folder = tempFolder()
    let now = Date()
    let status = AppStatus(
        pid: 1,
        version: "test",
        accessibilityTrusted: true,
        state: .recording,
        writtenAt: now
    )
    try AppStatusFile.write(status, in: folder)
    // Plays the app: once the request shows up in control.json, confirm it.
    DispatchQueue.global().async {
        let control = RecordingControl(dataDirectory: folder)
        for _ in 0..<200 {
            if let request = try? control.read().discardBuffersRequestedAt {
                var answered = status
                answered.buffersDiscardedAt = request
                try? AppStatusFile.write(answered, in: folder)
                return
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    // `send` sleeps while it waits, so it runs on a GCD thread instead of
    // holding one of the few threads Swift concurrency shares between tests.
    let outcome = try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            continuation.resume(
                with: Result {
                    try BufferDiscardRequest(dataDirectory: folder)
                        .send(now: now, timeout: 10, isRunning: { _ in true })
                }
            )
        }
    }

    #expect(outcome == .confirmed)
}

@Test func deleteWithoutARunningAppDoesNotWriteARequest() throws {
    let folder = tempFolder()
    let outcome = try BufferDiscardRequest(dataDirectory: folder).send(isRunning: { _ in false })
    #expect(outcome == .appNotRunning)
    #expect(
        !FileManager.default.fileExists(
            atPath: RecordingControl(dataDirectory: folder).fileURL.path
        )
    )
}

@Test func requestTimesAreWholeSecondsAndAlwaysNew() {
    let now = Date(timeIntervalSince1970: 1_000.7)
    #expect(
        BufferDiscardRequest.requestTime(now: now, previous: nil).timeIntervalSince1970 == 1_000
    )
    let again = BufferDiscardRequest.requestTime(
        now: now,
        previous: Date(timeIntervalSince1970: 1_000)
    )
    #expect(again.timeIntervalSince1970 == 1_001)
}

/// Collects the requests `LiveSources` confirms, from any thread.
private final class ConfirmedRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var dates: [Date] = []
    var all: [Date] { lock.withLock { dates } }
    func add(_ date: Date) { lock.withLock { dates.append(date) } }
}
