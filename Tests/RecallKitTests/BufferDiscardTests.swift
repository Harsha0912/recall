import Foundation
import RecallCore
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallKit

private actor DiscardCounter: CaptureSource {
    nonisolated let name = "Counter"
    private(set) var discards = 0
    let stopGate = Signal()
    let discardGate = Signal()
    private var held: Bool

    init(held: Bool = false) { self.held = held }

    func start() async throws {}
    func stop() async {
        if held { await stopGate.next() }
    }
    func apply(_ state: RecordingState) async {}
    func statusLine() async -> String { "fine" }
    func discardBuffered() async {
        if held { await discardGate.next() }
        held = false
        discards += 1
    }
}

@Test func aDiscardRequestInControlJSONReachesEverySourceOnce() async throws {
    let folder = temporaryFolder()
    let control = RecordingControl(dataDirectory: folder)
    try control.update { $0.discardBuffersRequestedAt = Date(timeIntervalSince1970: 100) }
    let counter = DiscardCounter()
    let confirmed = ConfirmedRequests()
    let live = LiveSources(sources: [counter]) { confirmed.add($0) }
    await live.start(control: control)

    let request = Date(timeIntervalSince1970: 200)
    try control.update { $0.discardBuffersRequestedAt = request }
    try await waitFor { confirmed.all == [request] }
    try control.update { $0.callMode = true }
    try await Task.sleep(for: .milliseconds(700))
    await live.stop()

    #expect(await counter.discards == 1)
    #expect(confirmed.all == [request])
}

@Test func aStoppingSourceCannotConfirmAnUnfinishedDiscard() async throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    let source = DiscardCounter(held: true)
    let confirmed = ConfirmedRequests()
    let live = LiveSources(
        sources: [source],
        onDiscard: { confirmed.add($0) },
        stopWait: { _ in }
    )
    await live.start(control: control)
    await live.stop()
    #expect(await live.report().stillStopping == [source.name])
    await live.start(control: control)

    let first = Date(timeIntervalSince1970: 100)
    do {
        defer {
            source.discardGate.send()
            source.stopGate.send()
        }
        try control.update { $0.discardBuffersRequestedAt = first }
        try await waitFor { !confirmed.all.isEmpty }
        #expect(await source.discards == 0)
        #expect(confirmed.all == [nil])
    }
    try await waitFor { await source.discards == 1 }
    await live.lateStopsFinished()
    await live.follow(control)
    #expect(await source.discards == 1)
    let second = first.addingTimeInterval(1)
    try control.update { $0.discardBuffersRequestedAt = second }
    await live.follow(control)
    #expect(confirmed.all == [nil, second])
    #expect(await source.discards == 2)
    await live.stop()
    await live.lateStopsFinished()
}

@Test func deleteFromTheCLIWaitsForTheAppToConfirm() async throws {
    let folder = temporaryFolder()
    let now = Date()
    let status = AppStatus(
        pid: 1,
        version: "test",
        accessibilityTrusted: true,
        state: .recording,
        writtenAt: now
    )
    try AppStatusFile.write(status, in: folder)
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
    let folder = temporaryFolder()
    let outcome = try BufferDiscardRequest(dataDirectory: folder).send(isRunning: { _ in false })
    #expect(outcome == .appNotRunning)
    #expect(
        !FileManager.default.fileExists(
            atPath: RecordingControl(dataDirectory: folder).fileURL.path
        )
    )
}

@Test func deleteWithoutARunningAppLeavesItsTimeForTheNextStart() throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let control = RecordingControl(dataDirectory: folder)
    let before = RecordingState(paused: true, callMode: true, visualRecordEnabled: false)
    try control.update { $0 = before }
    let now = Date(timeIntervalSince1970: 1_797_950_000)
    let request = BufferDiscardRequest(dataDirectory: folder)
    #expect(try request.send(now: now, isRunning: { _ in false }) == .appNotRunning)
    var expected = before
    expected.discardBuffersRequestedAt = now
    #expect(try control.read() == expected)

    try Data("{not json".utf8).write(to: control.fileURL)
    #expect(try request.send(now: now, isRunning: { _ in false }) == .appNotRunning)
    #expect(try Data(contentsOf: control.fileURL) == Data("{not json".utf8))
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

private final class ConfirmedRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var dates: [Date?] = []
    var all: [Date?] { lock.withLock { dates } }
    func add(_ date: Date?) { lock.withLock { dates.append(date) } }
}
