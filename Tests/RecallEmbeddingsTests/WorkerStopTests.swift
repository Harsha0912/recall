import Darwin
import Foundation
import RecallProcessTestSupport
import Testing

@testable import RecallEmbeddings

private func helper(_ path: String, _ arguments: [String] = []) throws -> WorkerProcess {
    try WorkerProcess(
        launch: EmbeddingWorkerLaunch(
            executable: URL(fileURLWithPath: path),
            arguments: arguments
        )
    )
}

private func inputIsClosed(_ worker: WorkerProcess) async -> Bool {
    await withCheckedContinuation { continuation in
        worker.queue.async { continuation.resume(returning: worker.input.isClosed) }
    }
}

@Test func aStopLeavesTheInputOpenForARequestThatMayBeUsingIt() async throws {
    let worker = try helper("/bin/cat")
    let descriptor = worker.input.pipe.fileHandleForWriting.fileDescriptor
    worker.queue.suspend()
    let request = Task { try await worker.exchange("made up", timeout: .seconds(600)) }

    worker.stop()
    worker.stop()
    let closedTooEarly = worker.input.isClosed || fcntl(descriptor, F_GETFD) == -1
    worker.queue.resume()

    #expect(!closedTooEarly)
    await #expect(throws: (any Error).self) { try await request.value }
    #expect(await inputIsClosed(worker))
    try await waitUntil("the helper to end") { kill(worker.processIdentifier, 0) != 0 }
}

@Test func aRequestAfterAStopFailsWithoutACrash() async throws {
    let worker = try helper("/bin/cat")
    #expect(try await worker.exchange("made up", timeout: .seconds(600)) == "made up")

    worker.stop()
    #expect(await inputIsClosed(worker))

    await #expect(throws: (any Error).self) {
        try await worker.exchange("made up", timeout: .seconds(600))
    }
}

@Test(arguments: [10, 1_000_000])
func aStopEndsARequestThatGetsNoAnswer(length: Int) async throws {
    let started = FileManager.default.temporaryDirectory
        .appendingPathComponent("worker-stop-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: started) }
    let script = "/usr/bin/head -c 1 > /dev/null; : > \"$0\"; exec /bin/sleep 900"
    let worker = try helper("/bin/sh", ["-c", script, started.path])
    let line = String(repeating: "a", count: length)
    let request = Task { try await worker.exchange(line, timeout: .seconds(800)) }
    do {
        try await waitUntil("the helper to read the request") {
            FileManager.default.fileExists(atPath: started.path)
        }
    } catch {
        worker.stop()
        throw error
    }

    let stopped = ContinuousClock.now
    worker.stop()

    await #expect(throws: (any Error).self) { try await request.value }
    #expect(ContinuousClock.now - stopped < .seconds(300))
    #expect(await inputIsClosed(worker))
    try await waitUntil("the helper to end") { kill(worker.processIdentifier, 0) != 0 }
}
