import Foundation
import RecallProcessTestSupport
import Testing

@testable import RecallScreen

private actor Runs {
    var started = 0
    var applied: [Int] = []
    var screenVersion = 1
    private var firstRunHeld: CheckedContinuation<Void, Never>?
    private var firstRunReleased = false

    func begin() -> Int {
        started += 1
        return screenVersion
    }

    func holdFirstRun() async {
        guard started == 1, !firstRunReleased else { return }
        await withCheckedContinuation { firstRunHeld = $0 }
    }

    var isHoldingFirstRun: Bool { firstRunHeld != nil }

    func releaseFirstRun() {
        firstRunReleased = true
        firstRunHeld?.resume()
        firstRunHeld = nil
    }

    func apply(_ version: Int) { applied.append(version) }
    func screenChanged() { screenVersion += 1 }
}

@Test func refreshesNeverOverlapAndTheNewestLandsLast() async throws {
    let runs = Runs()
    let refresh = CoalescingRefresh {
        let seen = await runs.begin()
        await runs.holdFirstRun()
        await runs.apply(seen)
    }

    let first = Task { await refresh.request() }
    try await waitUntil { await runs.isHoldingFirstRun }
    await runs.screenChanged()
    await refresh.request()
    await refresh.request()
    await runs.releaseFirstRun()
    await first.value

    #expect(await runs.started == 2)
    #expect(await runs.applied == [1, 2])
}
