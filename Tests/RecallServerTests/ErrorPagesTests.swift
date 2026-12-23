import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallServer

private let base = Date(timeIntervalSince1970: 1_764_324_000)

private func fill(_ database: RecallDatabase) throws {
    let texts = [
        "milk", "TypeError: x is undefined", "npm ERR! code ENOENT", "plain words",
        "rror: \u{301}", "ValueError: bad input",
    ]
    for index in 0..<60 {
        let start = base.addingTimeInterval(Double(index / 3) * 60)
        try database.moments.insert(
            Moment(
                timestamp: start,
                appName: index % 4 == 0 ? "Vault" : "Terminal",
                bundleID: index % 4 == 0 ? "com.example.Vault" : "com.apple.Terminal",
                windowTitle: index % 11 == 0 ? "404 Not Found" : "window \(index % 5)",
                url: index % 7 == 0 ? "https://example.com/\(index)" : nil,
                text: texts[index % texts.count],
                source: .accessibility,
                updatedAt: index % 5 == 0 ? start.addingTimeInterval(600) : nil
            )
        )
    }
}

@Test func errorsReadInPagesMatchReadingEverythingAtOnce() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try fill(test.database)
    let filters = [
        ShareFilter(),
        ShareFilter(bundleIDs: ["com.example.Vault"]),
        ShareFilter(hosts: ["example.com"]),
        ShareFilter(intervals: [
            AppHideInterval(
                bundleID: "com.apple.Terminal",
                start: base.addingTimeInterval(300),
                end: base.addingTimeInterval(720)
            )
        ]),
    ]
    for queries in [test.queries] + filters.map({ test.queries.hiding($0) }) {
        for (from, to) in [(-10.0, 100.0), (0, 20), (5, 12), (7.5, 7.6), (12, 13), (90, 100)] {
            let start = base.addingTimeInterval(from * 60)
            let end = base.addingTimeInterval(to * 60)
            let whole = try queries.database.moments.moments(
                from: start,
                to: end,
                newestFirst: true
            )
            for pageSize in [1, 2, 7, 200] {
                let scan = try queries.errorScan(from: start, to: end, pageSize: pageSize)
                #expect(scan.moments.map(\.id) == whole.map(\.id))
                let expected = whole.map { moment in
                    ErrorLineDetector.errors(in: moment.text, title: moment.windowTitle)
                }
                #expect(scan.errors == expected)
                #expect(scan.moments.allSatisfy { $0.text.isEmpty })
            }
        }
    }
}

@Test func savingGoesAheadBetweenPagesOfErrors() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try fill(test.database)
    let database = test.database
    var saved = 0
    _ = try test.queries.errorScan(
        from: base,
        to: base.addingTimeInterval(3_600),
        pageSize: 20
    ) {
        let done = DispatchSemaphore(value: 0)
        let landed = VisualLocks(false)
        Thread.detachNewThread {
            defer { done.signal() }
            do {
                try database.moments.insert(
                    Moment(
                        timestamp: base.addingTimeInterval(7_200),
                        appName: "Notes",
                        bundleID: "com.apple.Notes",
                        windowTitle: "saved meanwhile",
                        text: "saved",
                        source: .accessibility
                    )
                )
                landed.update { $0 = true }
            } catch {}
        }
        _ = done.wait(timeout: .now() + .seconds(longestWait))
        if landed.value { saved += 1 }
    }
    #expect(saved == 3)
}

@Test func errorsStopWhenTheRequestIsCancelled() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try fill(test.database)
    let queries = test.queries
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try queries.errorScan(from: base, to: base.addingTimeInterval(3_600)).moments.count
    }
    await #expect(throws: CancellationError.self) { _ = try await task.value }
}

@Test func theErrorAnswerMatchesReadingEverythingAtOnce() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try fill(test.database)
    for (minute, seconds, url) in [
        (1.5, 0.0, "https://www.google.com/search?q=bad+input"),
        (2.5, 300, "https://docs.example.org/errors"),
    ] {
        let start = base.addingTimeInterval(minute * 60)
        try test.database.moments.insert(
            Moment(
                timestamp: start,
                appName: "Browser",
                bundleID: "com.example.Browser",
                windowTitle: "Looking it up",
                url: url,
                text: "page",
                source: .accessibility,
                updatedAt: start.addingTimeInterval(seconds)
            )
        )
    }
    let end = base.addingTimeInterval(3_600)
    let whole = try test.database.moments.moments(from: base, to: end, newestFirst: true)
    let searches = try test.queries.searches(
        from: base,
        to: end.addingTimeInterval(RecallQueries.searchWindow),
        limit: 1_000,
        repeats: true
    )
    let expected = RecallQueries.errorNote(
        whole,
        searches: searches,
        limit: 20,
        timeZone: .current
    )

    let answer = try test.queries.recentErrors(
        QueryParameters([
            "since": base.ISO8601Format(),
            "until": end.ISO8601Format(),
            "limit": "20",
        ])
    )

    #expect(answer == expected)
    #expect(answer.contains("then searched \"bad input\""))
}

@Test func aScreenThatEndsBeforeItStartsIsLeftOutAsBefore() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    for (start, end) in [(300.0, 120.0), (240, 240), (360, 200)] {
        try test.database.moments.insert(
            Moment(
                timestamp: base.addingTimeInterval(start),
                appName: "Terminal",
                bundleID: "com.apple.Terminal",
                windowTitle: "clock moved back \(start)",
                text: "TypeError: x is undefined",
                source: .accessibility,
                updatedAt: base.addingTimeInterval(end)
            )
        )
    }
    let start = base.addingTimeInterval(180)
    let end = base.addingTimeInterval(600)
    let whole = try test.database.moments.moments(from: start, to: end, newestFirst: true)
    #expect(whole.count == 2)
    for pageSize in [1, 2, 200] {
        let scan = try test.queries.errorScan(from: start, to: end, pageSize: pageSize)
        #expect(scan.moments.map(\.id) == whole.map(\.id))
    }
}

@Test func screensDeletedOrSavedBetweenPagesOfErrorsNeverRepeatOrStopTheRead() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try fill(test.database)
    let end = base.addingTimeInterval(3_600)
    let before = try test.database.moments.moments(from: base, to: end, newestFirst: true)
    var pages = 0

    let scan = try test.queries.errorScan(from: base, to: end, pageSize: 20) {
        pages += 1
        guard pages == 1 else { return }
        try test.database.moments.delete(from: base, to: base.addingTimeInterval(300))
        try test.database.moments.insert(
            Moment(
                timestamp: base.addingTimeInterval(3_000),
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: "saved meanwhile",
                text: "saved",
                source: .accessibility
            )
        )
    }

    let left = Set(try test.database.moments.moments(from: base, to: end).map(\.id))
    let read = scan.moments.map(\.id)
    #expect(Set(read).count == read.count)
    #expect(read == before.map(\.id).filter { left.contains($0) })
}

@Test func recordingsOfRecallsOwnWindowsAreLeftOutOnBothSidesOfTheStart() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let start = base.addingTimeInterval(600)
    let end = base.addingTimeInterval(1_200)
    for (offset, bundleID, title) in [
        (-30.0, OwnApp.bundleID, "Recall before"), (-20, "com.apple.Terminal", "Terminal before"),
        (20, OwnApp.bundleID, "Recall after"), (30, "com.apple.Terminal", "Terminal after"),
    ] {
        try test.database.moments.insert(
            Moment(
                timestamp: start.addingTimeInterval(offset),
                appName: bundleID == OwnApp.bundleID ? "Recall" : "Terminal",
                bundleID: bundleID,
                windowTitle: title,
                text: "TypeError: \(title)",
                source: .accessibility,
                updatedAt: start.addingTimeInterval(offset + 50)
            )
        )
    }
    let scan = try test.queries.errorScan(from: start, to: end)
    #expect(scan.moments.map(\.windowTitle) == ["Terminal after", "Terminal before"])

    let answer = try test.queries.recentErrors(
        QueryParameters(["since": start.ISO8601Format(), "until": end.ISO8601Format()])
    )
    #expect(answer.contains("TypeError: Terminal before"))
    #expect(answer.contains("TypeError: Terminal after"))
    #expect(!answer.contains("Recall before"))
    #expect(!answer.contains("Recall after"))
}
