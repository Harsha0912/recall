import ArgumentParser
import Foundation
import Testing

@testable import RecallCLI

private final class WindowLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []

    func add(_ event: String) {
        lock.withLock { events.append(event) }
    }

    var all: [String] { lock.withLock { events } }
}

private func fakeCheck(
    shares: ExclusionShares,
    permitted: Bool = true,
    log: WindowLog
) -> ExclusionCheckRun {
    ExclusionCheckRun(
        hasPermission: { permitted },
        showWindow: {
            log.add("shown on main: \(Thread.isMainThread)")
            return { log.add("closed") }
        },
        measure: {
            log.add("measured")
            return shares
        },
        drawDelay: 0
    )
}

@Test func theExclusionCheckRunsToTheEndWhenStartedOffTheMainThread() async throws {
    let log = WindowLog()
    let check = fakeCheck(shares: ExclusionShares(unfiltered: 0.04, filtered: 0), log: log)

    let outcome = try await Task.detached { try await check.run { _ in } }.value

    #expect(outcome == .passed)
    #expect(log.all == ["shown on main: true", "measured", "closed"])
}

@Test func theExclusionCheckReportsALeakAndClosesTheWindow() async throws {
    let log = WindowLog()
    let check = fakeCheck(shares: ExclusionShares(unfiltered: 0.04, filtered: 0.04), log: log)
    let lines = WindowLog()

    let outcome = try await check.run { lines.add($0) }

    #expect(outcome == .leaked)
    #expect(lines.all.last == "FAILED: the filter let the window through.")
    #expect(log.all.last == "closed")
}

@Test func theExclusionCheckIsInconclusiveWhenTheSquareNeverShows() async throws {
    let check = fakeCheck(shares: ExclusionShares(unfiltered: 0, filtered: 0), log: WindowLog())

    #expect(try await check.run { _ in } == .inconclusive)
}

@Test func theExclusionCheckStopsBeforeShowingAWindowWithoutPermission() async throws {
    let log = WindowLog()
    let check = fakeCheck(
        shares: ExclusionShares(unfiltered: 1, filtered: 0),
        permitted: false,
        log: log
    )

    #expect(try await check.run { _ in } == .noPermission)
    #expect(log.all.isEmpty)
}

@Test func theExclusionCheckCommandIsAnAsyncCommand() {
    let command: Any.Type = VisualCheckExclusionCommand.self
    #expect(command is any AsyncParsableCommand.Type)
}
