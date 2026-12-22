import Foundation
import RecallProcessTestSupport
import RecallTestSupport
import Testing

private let shell = URL(fileURLWithPath: "/bin/sh")

@Test func aProgramThatPrintsMoreThanAPipeHoldsStillEnds() async throws {
    let result = try await runProcess(shell, ["-c", "yes x | head -c 1000000; exit 3"])
    #expect(result.output.utf8.count == 1_000_000)
    #expect(result.status == 3)
}

@Test func aProgramPastItsLimitIsStoppedAndNamed() async throws {
    let ready = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: ready) }
    let slow = try TestProcess(
        shell,
        ["-c", "echo started; mkdir '\(ready.path)'; exec sleep 600"]
    )
    defer { slow.stop() }
    let other = try TestProcess(URL(fileURLWithPath: "/bin/sleep"), ["600"])
    defer { other.stop() }
    try await waitFor(within: 300) { FileManager.default.fileExists(atPath: ready.path) }
    let error = await #expect(throws: ProcessTookTooLong.self) { try await slow.finish(within: 2) }
    #expect(error?.description.contains("exec sleep 600 was still running after 2.0") == true)
    #expect(error?.description.contains("started") == true)
    #expect(try await slow.finish().status == SIGKILL)
    #expect(other.isRunning)
}

@Test func aProgramThatIsAlreadyGoneIsNotWaitedFor() async throws {
    let process = try TestProcess(shell, ["-c", "cat"], input: Data("hello".utf8))
    try await waitFor { !process.isRunning }
    let result = try await process.finish(within: 60)
    #expect(result.output == "hello")
    #expect(result.status == 0)
}
