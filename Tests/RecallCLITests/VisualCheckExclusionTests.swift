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

private func measured(
    everyApp: Double = 1,
    excludedApp: Double? = 0,
    windowID: Double = 0,
    ownProcessOnly: Double = 0,
    excludedAppAndWindow: Double = 0,
    elsewhere: Double = 0
) -> ExclusionCheck.Result {
    var shots = [ExclusionCheck.Shot(route: .everyApp, inside: everyApp, includedApps: 40)]
    if let excludedApp {
        shots.append(
            ExclusionCheck.Shot(
                route: .excludedApp,
                inside: excludedApp,
                includedApps: 38,
                exceptedWindows: 2
            )
        )
    }
    shots.append(ExclusionCheck.Shot(route: .windowID, inside: windowID, includedApps: 40))
    shots.append(
        ExclusionCheck.Shot(
            route: .ownProcessOnly,
            inside: ownProcessOnly,
            includedApps: 39,
            sameBundleIncluded: true
        )
    )
    if excludedApp != nil {
        shots.append(
            ExclusionCheck.Shot(route: .excludedAppAndWindow, inside: excludedAppAndWindow)
        )
    }
    return ExclusionCheck.Result(
        foundWindow: true,
        ownProcessID: 4_242,
        ownerProcessID: 4_242,
        ownerBundleID: "io.github.harsha0912.recall",
        sameBundleProcessIDs: [4_100],
        shots: shots,
        elsewhere: elsewhere
    )
}

private let passing = measured()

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
        shares: measured(excludedApp: 1),
        log: log
    )
    let lines = WindowLog()

    let outcome = try await check.run { lines.add($0) }

    #expect(outcome == .leaked)
    #expect(lines.all.last?.hasPrefix("LEAK: a window of an app on the exclusion list") == true)
    #expect(log.all.last == "closed")
}

@Test func theExclusionCheckIsInconclusiveWhenTheSquareNeverShows() async throws {
    let check = fakeCheck(shares: measured(everyApp: 0), log: WindowLog())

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
    let result = measured(elsewhere: 0.0459)

    #expect(ExclusionCheckRun.report(result, write: { _ in }) == .passed)
}

@Test func aWindowLeftOutByItsAppStillFailsWhenTheWindowIDRouteLeaks() {
    let lines = WindowLog()
    let result = measured(windowID: 0.5)

    #expect(ExclusionCheckRun.report(result, write: { lines.add($0) }) == .leaked)
    #expect(lines.all.last?.hasPrefix("LEAK: a window left out by its window ID") == true)
}

@Test func theOwnProcessRouteIsOnlyADiagnostic() {
    let lines = WindowLog()
    let result = measured(ownProcessOnly: 1, excludedAppAndWindow: 1)

    #expect(ExclusionCheckRun.report(result, write: { lines.add($0) }) == .passed)
    #expect(lines.all.contains { $0.hasPrefix("Note: leaving out only this process ID") })
    #expect(lines.all.contains { $0.hasPrefix("Note: also listing the left-out app's window") })
    #expect(!lines.all.contains { $0.hasPrefix("LEAK") })
}

@Test func theCheckPrintsTheOwnerAndThePlansWithNoTitles() {
    let lines = WindowLog()

    _ = ExclusionCheckRun.report(passing, write: { lines.add($0) })

    #expect(lines.all.contains("This process: pid 4242"))
    #expect(
        lines.all.contains(
            "Its window's owner as ScreenCaptureKit reports it: pid 4242, "
                + "bundle ID io.github.harsha0912.recall"
        )
    )
    #expect(lines.all.contains("Other processes with that bundle ID: 1 (pid 4100)"))
    #expect(
        lines.all.contains {
            $0.contains("own process ID only")
                && $0.contains(
                    "39 apps included, 0 windows excepted, a process with the same bundle ID included"
                )
        }
    )
    #expect(lines.all.contains { $0.contains("(38 apps included, 2 windows excepted)") })
    #expect(!lines.all.contains { $0.contains(ExclusionCheck.windowTitle) })
}

@Test func aWindowWithNoBundleIDCannotPass() {
    let lines = WindowLog()

    #expect(
        ExclusionCheckRun.report(measured(excludedApp: nil), write: { lines.add($0) })
            == .inconclusive
    )
    #expect(
        lines.all.last?.hasPrefix(
            "Inconclusive: ScreenCaptureKit gave the check's window no bundle ID"
        ) == true
    )
}

@Test func aLeakExitsWithItsOwnCode() {
    #expect(ExclusionCheckRun.leakExitCode == 2)
    #expect(ExitCode(ExclusionCheckRun.leakExitCode) != ExitCode.failure)
}

@Test func aHalfCoveredWindowIsInconclusive() {
    let result = measured(everyApp: 0.5)

    #expect(ExclusionCheckRun.report(result, write: { _ in }) == .inconclusive)
}
