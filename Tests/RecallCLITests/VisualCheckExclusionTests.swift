import ArgumentParser
import Foundation
import Testing

@testable import RecallCLI
import RecallScreen

private final class WindowLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []

    func add(_ event: String) {
        lock.withLock { events.append(event) }
    }

    var all: [String] { lock.withLock { events } }
}

private let passing = ExclusionCheck.Result(foundWindow: true, unfiltered: 1)

private func fakeCheck(
    shares: ExclusionCheck.Result,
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
    let check = fakeCheck(shares: passing, log: log)

    let outcome = try await Task.detached { try await check.run { _ in } }.value

    #expect(outcome == .passed)
    #expect(log.all == ["shown on main: true", "measured", "closed"])
}

@Test func theExclusionCheckReportsALeakAndClosesTheWindow() async throws {
    let log = WindowLog()
    let check = fakeCheck(
        shares: ExclusionCheck.Result(foundWindow: true, unfiltered: 1, withoutProcess: 1),
        log: log
    )
    let lines = WindowLog()

    let outcome = try await check.run { lines.add($0) }

    #expect(outcome == .leaked)
    #expect(lines.all.last == "FAILED: the filter let a window of a left-out process through.")
    #expect(log.all.last == "closed")
}

@Test func theExclusionCheckIsInconclusiveWhenTheSquareNeverShows() async throws {
    let check = fakeCheck(shares: ExclusionCheck.Result(foundWindow: true), log: WindowLog())

    #expect(try await check.run { _ in } == .inconclusive)
}

@Test func theExclusionCheckStopsBeforeShowingAWindowWithoutPermission() async throws {
    let log = WindowLog()
    let check = fakeCheck(
        shares: passing,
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

@Test func magentaElsewhereOnTheScreenIsNotALeak() {
    let lines = WindowLog()
    let result = ExclusionCheck.Result(foundWindow: false, elsewhere: 0.0459)

    #expect(ExclusionCheckRun.report(result, write: { lines.add($0) }) == .inconclusive)
    #expect(lines.all.contains { $0.hasPrefix("Inconclusive") })
}

@Test func otherMagentaAroundTheWindowDoesNotFailTheCheck() {
    let result = ExclusionCheck.Result(foundWindow: true, unfiltered: 1, elsewhere: 0.0459)

    #expect(ExclusionCheckRun.report(result, write: { _ in }) == .passed)
}

@Test func aWindowLeftOutOnlyByProcessStillFailsWhenThePrivateTitleLeaks() {
    let lines = WindowLog()
    let result = ExclusionCheck.Result(foundWindow: true, unfiltered: 1, withoutWindow: 0.5)

    #expect(ExclusionCheckRun.report(result, write: { lines.add($0) }) == .leaked)
    #expect(lines.all.last == "FAILED: the filter let a window with a private title through.")
}

@Test func aHalfCoveredWindowIsInconclusive() {
    let result = ExclusionCheck.Result(foundWindow: true, unfiltered: 0.5)

    #expect(ExclusionCheckRun.report(result, write: { _ in }) == .inconclusive)
}
