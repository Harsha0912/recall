import Foundation
import RecallCore
import RecallProcessTestSupport
import ScreenCaptureKit
import Testing
import os

@testable import RecallScreen

private actor Rest {
    private var isOver = false
    private var hasBegun = false
    private var watching: [CheckedContinuation<Void, Never>] = []
    private var held: [CheckedContinuation<Void, Never>] = []

    func hold() async {
        hasBegun = true
        for watcher in watching { watcher.resume() }
        watching = []
        if !isOver { await withCheckedContinuation { held.append($0) } }
    }

    func begun() async {
        if !hasBegun { await withCheckedContinuation { watching.append($0) } }
    }

    func end() {
        isOver = true
        for waiting in held { waiting.resume() }
        held = []
    }
}

private final class RestingDisplay: CapturedDisplay {
    let displayID: UInt32 = 1
    let nap = Rest()

    func start() async throws {}
    func retire() {}
    func stop() async {}
    func rest(_ resting: Bool) async { await nap.hold() }
    func update(_ filter: SCContentFilter) async -> Bool { false }
    func takeTicketDenial() -> Bool { false }
    func steadyCounts() -> SteadyCounts? { nil }
}

private final class Reports: Sendable {
    private let lines = OSAllocatedUnfairLock(initialState: [String]())
    var all: [String] { lines.withLock { $0 } }
    func add(_ line: String) { lines.withLock { $0.append(line) } }
}

@Test func aSlowDownThatMacOSNeverAnswersIsReported() async throws {
    let display = RestingDisplay()
    let nap = display.nap
    let limit = Duration.seconds(77)
    let deadline = CaptureDeadline(refresh: limit) { asked in
        if asked == limit { return await nap.begun() }
        try await Task.sleep(for: .seconds(86_400))
    }
    let source = ScreenCaptureFrameSource(deadline: deadline)
    let flow = FrameFlow(
        maxFramesPerSecond: 10,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(),
        listWindows: { [] },
        ownWindows: OwnWindows()
    )
    await source.beginFlow(
        flow,
        plan: CaptureFilterPlan(includedProcessIDs: [10], exceptedWindowIDs: []),
        displays: [1]
    )
    try await source.startDisplay(display)
    let reports = Reports()
    await source.reportStops { reports.add($0) }

    let resting = Task { await source.periodicRefresh(for: flow, resting: true) }
    await nap.begun()
    do {
        try await waitUntil("the slow answer to be reported") { !reports.all.isEmpty }
    } catch {
        await nap.end()
        throw error
    }
    let reported = reports.all
    await nap.end()
    await resting.value

    #expect(reported == ["macOS stopped answering"])
}
