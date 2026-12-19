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

    private struct EarlierPage: Decodable {
        struct Slot: Decodable {
            var apps: Int?
        }

        var appSets: [VisibleApps]
        var slots: [Slot]
    }

    private func ids(_ count: Int, length: Int = 24, salt: Int = 0) -> [String] {
        (0..<count).map { index in
            let name = String(format: "com.example.%03d.%05d.", index, salt)
            return name + String(repeating: "x", count: max(0, length - name.utf8.count))
        }
    }

    @Test func aWideAppListRoundTripsAndAnEarlierReaderSeesNoWitnessForIt() throws {
        let small = VisibleApps(
            bundleIDs: ids(CoverageLimits.earlierVisibleApps),
            browserWindows: 1
        )
        let wide = VisibleApps(bundleIDs: ids(100), browserWindows: 2)
        let full = VisibleApps(bundleIDs: ids(CoverageLimits.maxVisibleApps), browserWindows: 0)
        let original = page([
            fresh(1, apps: small), fresh(2, apps: wide), fresh(3, apps: full), fresh(4, apps: wide),
            fresh(5),
        ])
        try original.check()
        #expect(original.fittingWitnesses() == original)

        let data = try JSONEncoder().encode(original)

        #expect(try JSONDecoder().decode(CoveragePage.self, from: data) == original)
        let earlier = try JSONDecoder().decode(EarlierPage.self, from: data)
        #expect(earlier.appSets == [small])
        #expect(earlier.slots.map(\.apps) == [0, nil, nil, nil, nil])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.components(separatedBy: "com.example.099.").count == 3)
    }

    @Test func extendedListsSurviveWithoutExposingPartialListsToOldReaders() throws {
        let previous = VisibleApps(bundleIDs: ids(128), browserWindows: 0)
        let extended = VisibleApps(bundleIDs: ids(129), browserWindows: 2)
        let original = page([
            fresh(1, apps: previous), fresh(2, apps: extended), fresh(3, apps: extended),
        ])
        let bytes = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(CoveragePage.self, from: bytes) == original)
        var encoded = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var slots = try #require(encoded["slots"] as? [[String: Any]])
        #expect(slots.map { $0["apps"] as? Int } == [nil, nil, nil])
        #expect(slots.map { $0["wideApps"] as? Int } == [0, nil, nil])
        #expect(slots.map { $0["extendedApps"] as? Int } == [nil, 0, 0])
        let lists = try #require(encoded["extendedAppSets"] as? [[String: Any]])
        #expect(lists.count == 1)
        func refused(_ object: [String: Any]) throws {
            let changed = try JSONSerialization.data(withJSONObject: object)
            #expect(throws: CoverageProblem.overLimit) {
                try JSONDecoder().decode(CoveragePage.self, from: changed)
            }
        }
        var old = encoded
        old["wideAppSets"] = lists
        try refused(old)
        old = encoded
        old["extendedAppSets"] = Array(repeating: lists[0], count: CoverageLimits.maxAppSets)
        try refused(old)
        slots[1]["wideApps"] = 0
        encoded["slots"] = slots
        try refused(encoded)
        slots[1]["wideApps"] = nil
        slots[1]["extendedApps"] = 1
        encoded["slots"] = slots
        try refused(encoded)
    }

    @Test func aPageWithOnlySmallListsIsStoredWithTheEarlierKeysOnly() throws {
        let small = VisibleApps(
            bundleIDs: ids(CoverageLimits.earlierVisibleApps),
            browserWindows: 0
        )
        let data = try JSONEncoder().encode(page([fresh(1, apps: small), fresh(2)]))

        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(
            Set(object.keys) == [
                "version", "path", "displayID", "session", "start", "end", "movie", "appSets",
                "slots",
            ]
        )
        let slots = try #require(object["slots"] as? [[String: Any]])
        #expect(slots.allSatisfy { $0["wideApps"] == nil })
        #expect(slots.map { $0["apps"] as? Int } == [0, nil])
    }

    @Test func onlyTheExactCaptureFilterMarkReadsAsFullAttribution() throws {
        let apps = VisibleApps(bundleIDs: ["com.example.one"], browserWindows: 0)
        var marked = page([fresh(1, apps: apps)])
        #expect(marked.attribution == .windowListings)
        #expect(SegmentEvidence(session: marked.session, slots: []).attribution == .windowListings)
        marked.attribution = .captureFilter
        let data = try JSONEncoder().encode(marked)

        #expect(try JSONDecoder().decode(CoveragePage.self, from: data) == marked)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["attribution"] as? String == "captureFilter")
        for other in ["windowListings", "CaptureFilter", "captureFilter ", "", "complete"] {
            object["attribution"] = other
            let changed = try JSONSerialization.data(withJSONObject: object)
            let read = try JSONDecoder().decode(CoveragePage.self, from: changed)
            #expect(read.attribution == .windowListings, "mark \(other)")
        }
        object["attribution"] = nil
        let absent = try JSONSerialization.data(withJSONObject: object)
        #expect(
            try JSONDecoder().decode(CoveragePage.self, from: absent).attribution == .windowListings
        )
        object["attribution"] = true
        let wrongType = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(CoveragePage.self, from: wrongType)
        }
    }

    @Test func aSlotNamingBothTablesOrAMissingEntryIsRejected() throws {
        let wide = VisibleApps(bundleIDs: ids(40), browserWindows: 0)
        let data = try JSONEncoder().encode(page([fresh(1, apps: wide)]))
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var slots = try #require(object["slots"] as? [[String: Any]])

        slots[0]["apps"] = 0
        object["slots"] = slots
        let both = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: CoverageProblem.overLimit) {
            try JSONDecoder().decode(CoveragePage.self, from: both)
        }
        slots[0]["apps"] = nil
        slots[0]["wideApps"] = 1
        object["slots"] = slots
        let missing = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: CoverageProblem.overLimit) {
            try JSONDecoder().decode(CoveragePage.self, from: missing)
        }
        object["wideAppSets"] = Array(
            repeating: ["bundleIDs": ["a"], "browserWindows": 0] as [String: Any],
            count: CoverageLimits.maxAppSets + 1
        )
        let crowded = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: CoverageProblem.overLimit) {
            try JSONDecoder().decode(CoveragePage.self, from: crowded)
        }
    }

    @Test func fittingDropsOnlyTheWitnessesThatCannotBeStored() throws {
        let over = VisibleApps(bundleIDs: ids(CoverageLimits.maxVisibleApps + 1), browserWindows: 0)
        let unsorted = VisibleApps(bundleIDs: ["b", "a"], browserWindows: 0)
        let good = VisibleApps(bundleIDs: ids(CoverageLimits.maxVisibleApps), browserWindows: 0)
        let mixed = page([fresh(1, apps: over), fresh(2, apps: good), fresh(3, apps: unsorted)])
        #expect(throws: CoverageProblem.badSlot(0)) { try mixed.check() }
        let fitted = mixed.fittingWitnesses()
        try fitted.check()
        #expect(fitted.slots.map(\.apps) == [nil, good, nil])
        #expect(fitted.withoutWitnesses().slots.allSatisfy { $0.apps == nil })
        #expect(fitted.hasWitness && !fitted.withoutWitnesses().hasWitness)

        let many = page(
            (0..<300).map {
                fresh(Double($0), apps: VisibleApps(bundleIDs: ids(2, salt: $0), browserWindows: 0))
            }
        )
        let counted = many.fittingWitnesses()
        try counted.check()
        #expect(counted.slots.filter { $0.apps != nil }.count == CoverageLimits.maxAppSets)
        #expect(counted.slots.prefix(CoverageLimits.maxAppSets).allSatisfy { $0.apps != nil })

        let heavy = page(
            (0..<40).map {
                fresh(
                    Double($0),
                    apps: VisibleApps(
                        bundleIDs: ids(CoverageLimits.maxVisibleApps, length: 255, salt: $0),
                        browserWindows: 0
                    )
                )
            }
        )
        let weighed = heavy.fittingWitnesses()
        try weighed.check()
        let each = CoverageLimits.maxVisibleApps * (CoverageLimits.maxTextBytes + 3)
        #expect(
            weighed.slots.filter { $0.apps != nil }.count == CoverageLimits.maxWitnessBytes / each
        )
        #expect(weighed.slots[0].apps != nil && weighed.slots[39].apps == nil)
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
