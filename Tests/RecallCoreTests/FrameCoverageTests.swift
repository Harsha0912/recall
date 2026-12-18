import Foundation
import RecallCore
import Testing

@Suite struct FrameCoverageTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let digest = String(repeating: "a", count: 64)

    private func at(_ seconds: TimeInterval) -> Date { base.addingTimeInterval(seconds) }

    private func fresh(
        _ second: TimeInterval,
        restriction: FrameRestriction = .shareable,
        apps: VisibleApps? = nil
    ) -> CoverageSlot {
        CoverageSlot(
            start: at(second),
            end: at(second + 0.5),
            state: .fresh(offsetMilliseconds: Int(second * 1_000), source: .snapshot),
            restriction: restriction,
            apps: apps
        )
    }

    private func page(_ slots: [CoverageSlot], movie: Bool = true, end: TimeInterval = 300)
        -> CoveragePage
    {
        CoveragePage(
            path: "media/page/2027-01-15/id.cov.enc",
            displayID: 3,
            session: CaptureSessionID(),
            start: at(0),
            end: at(end),
            movie: movie
                ? CoverageMovie(file: "movie", bytes: 10, width: 4, height: 2, sha256: digest)
                : nil,
            slots: slots
        )
    }

    @Test func pagesRoundTripAndStoreEachAppSetOnce() throws {
        let apps = VisibleApps(
            bundleIDs: ["com.example.one", "com.example.two"],
            browserWindows: 2
        )
        let original = page([
            fresh(1, apps: apps),
            fresh(2, apps: apps),
            CoverageSlot(start: at(3), end: at(4), state: .unchanged(since: at(2)), apps: apps),
            CoverageSlot(start: at(4), end: at(9), state: .blocked(.blockedSite)),
            CoverageSlot(start: at(9), end: at(10), state: .missing(.sourceIdle)),
        ])
        try original.check()

        let data = try JSONEncoder().encode(original)
        let text = String(decoding: data, as: UTF8.self)

        #expect(try JSONDecoder().decode(CoveragePage.self, from: data) == original)
        #expect(text.components(separatedBy: "com.example.one").count == 2)
    }

    @Test func oneLocalOnlySlotRestrictsEveryKeptSlotOfThePage() throws {
        let mixed = page([fresh(1), fresh(2, restriction: .localOnly(.addressUnknown))])
        try mixed.check()
        #expect(mixed.isLocalOnly)
        #expect(mixed.restriction(of: mixed.slots[0]) == .localOnly(.addressUnknown))
        #expect(!page([fresh(1)]).isLocalOnly)
    }

    @Test func malformedPagesAreRejected() {
        func apps(_ ids: [String], browsers: Int = 0) -> CoveragePage {
            page([fresh(1, apps: VisibleApps(bundleIDs: ids, browserWindows: browsers))])
        }
        let tooMany = (0...CoverageLimits.maxVisibleApps).map { String(format: "app.%03d", $0) }
        var future = page([fresh(1)])
        future.version = CoverageLimits.version + 1
        var badDigest = page([fresh(1)])
        badDigest.movie?.sha256 = String(repeating: "A", count: 64)
        var blockedWithApps = CoverageSlot(start: at(1), end: at(2), state: .blocked(.away))
        blockedWithApps.apps = VisibleApps(bundleIDs: ["a"], browserWindows: 0)
        var blockedLocalOnly = CoverageSlot(start: at(1), end: at(2), state: .missing(.other))
        blockedLocalOnly.restriction = .localOnly(.addressUnknown)
        let looser = CoverageSlot(start: at(2), end: at(3), state: .unchanged(since: at(1)))
        let orphanRepeat = CoverageSlot(start: at(5), end: at(6), state: .unchanged(since: at(4)))
        var shareableWithWindows = fresh(1)
        shareableWithWindows.affectedWindows = [9]
        var unsortedWindows = fresh(1, restriction: .localOnly(.addressUnknown))
        unsortedWindows.affectedWindows = [9, 3]
        let long = CoverageSlot(start: at(1), end: at(301), state: .blocked(.paused))
        let bad: [(CoveragePage, CoverageProblem)] = [
            (future, .unsupportedVersion(CoverageLimits.version + 1)),
            (badDigest, .badMovie),
            (apps(tooMany), .badSlot(0)),
            (apps(["b", "a"]), .badSlot(0)),
            (apps(["a", "a"]), .badSlot(0)),
            (apps([""]), .badSlot(0)),
            (apps([]), .badSlot(0)),
            (apps(["a"], browsers: -1), .badSlot(0)),
            (page([blockedWithApps], movie: false), .badSlot(0)),
            (page([blockedLocalOnly], movie: false), .badSlot(0)),
            (page([fresh(1, restriction: .localOnly(.addressUnknown)), looser]), .looserRepeat(1)),
            (page([fresh(1), orphanRepeat]), .badSlot(1)),
            (page([shareableWithWindows]), .badSlot(0)),
            (page([unsortedWindows]), .badSlot(0)),
            (page([fresh(2), fresh(1)]), .badSlot(1)),
            (page([fresh(1), fresh(1.2)]), .badSlot(1)),
            (page([fresh(1)], movie: false), .badMovie),
            (page([CoverageSlot(start: at(1), end: at(2), state: .missing(.other))]), .badMovie),
            (page([fresh(1)], end: CoverageLimits.maxSegmentSpan + 1), .badSpan),
            (page([long], movie: false), .badSlot(0)),
            (page([], movie: false), .overLimit),
        ]
        for (index, entry) in bad.enumerated() {
            #expect(throws: entry.1, "case \(index)") { try entry.0.check() }
        }
    }

    @Test func longGapPagesAreAllowedWithoutAMovie() throws {
        let day = CoverageSlot(start: at(0), end: at(80_000), state: .blocked(.away))
        try page([day], movie: false, end: 80_000).check()
        let repeatOnly = CoverageSlot(
            start: at(0),
            end: at(60),
            state: .unchanged(since: at(-30)),
            restriction: .localOnly(.addressUnknown)
        )
        try page([repeatOnly], movie: false, end: 60).check()
    }
}
