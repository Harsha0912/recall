import Foundation
import RecallCore
import RecallTestSupport
import Testing

@testable import RecallKit

private let vault = "com.example.Vault"
private let start = Date(timeIntervalSince1970: 1_800_000_000)

private struct Launch {
    let folder = temporaryFolder()

    init(hideAt seconds: Double = 0) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ConfigFile.setAppHide(
            vault,
            duration: .oneHour,
            dataDirectory: folder,
            now: start + seconds
        )
    }

    var filter: ShareFilter {
        get throws { try ConfigFile.load(dataDirectory: folder).claudeHidden }
    }

    func writeStatus(at seconds: Double) throws {
        let status = AppStatus(
            pid: 1,
            version: "test",
            accessibilityTrusted: true,
            state: .recording,
            writtenAt: start + seconds
        )
        try AppStatusFile.write(status, in: folder)
    }

    @discardableResult
    func open(at seconds: Double) throws -> AppHideClock {
        let steady = ContinuousClock.now
        var clock = AppHideClock.resuming(in: folder, now: start + seconds, steady: steady)
        try clock.check(dataDirectory: folder, now: start + seconds, steady: steady)
        return clock
    }

    func hides(_ seconds: Double) throws -> Bool {
        try filter.hides(bundleID: vault, url: nil, at: start + seconds)
    }
}

@Test func aTimerCarriesOnAfterRecallWasClosed() throws {
    let launch = try Launch()
    try launch.writeStatus(at: 600)

    try launch.open(at: -1_800)

    let shown = try launch.filter.activeAppHides(now: start - 1_800)
    #expect(shown.map(\.until) == [start + 1_200])
    #expect(try launch.hides(-1_800) && launch.hides(1_199) && launch.hides(3_599))
    #expect(try !launch.hides(-1_802))
}

@Test func aTimerChosenJustAfterTheLastStatusCarriesOnToo() throws {
    let launch = try Launch(hideAt: 1.7)
    try launch.writeStatus(at: 0)

    try launch.open(at: -1_800)

    #expect(try launch.hides(-1_800))
}

@Test(arguments: ["missing", "damaged", "empty", "old", "far"])
func anUnhelpfulStatusLeavesTheTimerAsItWas(status: String) throws {
    let launch = try Launch()
    let file = AppStatusFile.url(in: launch.folder)
    switch status {
    case "damaged": try Data(#"{"writtenAt": "soon"}"#.utf8).write(to: file)
    case "empty": try Data().write(to: file)
    case "old": try launch.writeStatus(at: -90_000_000)
    case "far": try launch.writeStatus(at: 90_000_000)
    default: break
    }
    let before = try launch.filter

    for seconds in [-1_800.0, 600, 5_000] { try launch.open(at: seconds) }

    #expect(try launch.filter == before)
}

@Test(arguments: [3.0, 0.5, -3])
func aSmallCorrectionKeepsTheTimerAndItsEnd(moved seconds: Double) throws {
    let launch = try Launch()
    try launch.writeStatus(at: 600)
    let before = try launch.filter

    try launch.open(at: 600 - seconds)

    #expect(try launch.filter == before)
    let shown = try launch.filter.activeAppHides(now: start + 600 - seconds)
    #expect(shown.map(\.until) == [start + 3_600])
}

@Test func aSmallCorrectionPastTheStartOnlyAddsTime() throws {
    let launch = try Launch()
    try launch.writeStatus(at: 2)
    let before = try launch.filter.intervals

    try launch.open(at: -3)

    #expect(try Array(launch.filter.intervals.prefix(before.count)) == before)
    #expect(try launch.hides(-3) && launch.hides(0) && launch.hides(3_599))
    #expect(try !launch.hides(-5))
}

@Test func openingAgainAddsNothingOnceTheStatusIsWritten() throws {
    let launch = try Launch()
    try launch.writeStatus(at: 600)
    try launch.open(at: -1_800)
    try launch.writeStatus(at: -1_800)
    let after = try launch.filter

    for seconds in [-1_790.0, -1_000, 100] {
        try launch.open(at: seconds)
        try launch.writeStatus(at: seconds)
    }

    #expect(try launch.filter == after)
}

@Test func anEndedTimerStaysEndedAfterRecallWasClosed() throws {
    let launch = try Launch()
    try launch.writeStatus(at: 3_700)
    let before = try launch.filter

    try launch.open(at: -1_800)

    #expect(try launch.filter == before)
}

@Test func aTimerWaitsForSettingsThatCannotBeReadAtLaunch() throws {
    let launch = try Launch()
    try launch.writeStatus(at: 600)
    let file = ConfigFile.url(in: launch.folder)
    let good = try Data(contentsOf: file)
    try Data("{".utf8).write(to: file)
    let steady = ContinuousClock.now
    var clock = AppHideClock.resuming(in: launch.folder, now: start - 1_800, steady: steady)
    #expect(throws: (any Error).self) {
        try clock.check(dataDirectory: launch.folder, now: start - 1_800, steady: steady)
    }
    try good.write(to: file)
    try launch.writeStatus(at: -1_800)

    try clock.check(
        dataDirectory: launch.folder,
        now: start - 1_795,
        steady: steady + .seconds(5)
    )

    #expect(try launch.hides(-1_800) && launch.hides(-1_795))
}
