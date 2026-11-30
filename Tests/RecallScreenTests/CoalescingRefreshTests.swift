import Foundation
import Testing

@testable import RecallScreen

/// Counts runs and remembers which "window list" each run saw.
private actor Runs {
    var started = 0
    var applied: [Int] = []
    var screenVersion = 1

    func begin() -> Int {
        started += 1
        return screenVersion
    }

    func apply(_ version: Int) { applied.append(version) }
    func screenChanged() { screenVersion += 1 }
}

/// A refresh asked for while one runs never runs beside it: it runs once
/// after it, so the newest window list is the one applied last.
@Test func refreshesNeverOverlapAndTheNewestLandsLast() async throws {
    let runs = Runs()
    let refresh = CoalescingRefresh {
        let seen = await runs.begin()
        try? await Task.sleep(for: .milliseconds(200))
        await runs.apply(seen)
    }

    let first = Task { await refresh.request() }
    try await Task.sleep(for: .milliseconds(50))
    await runs.screenChanged()
    await refresh.request()
    await refresh.request()
    await first.value

    #expect(await runs.started == 2)
    #expect(await runs.applied == [1, 2])
}
