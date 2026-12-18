import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

@MainActor
private func latestPanel(_ fixture: PanelSearchFixture) async -> SearchPanelModel {
    let model = SearchPanelModel()
    var state = MenuState()
    state.isDatabaseOpen = true
    model.update(state, search: fixture.search)
    await model.refresh(model.request, using: fixture.search)
    return model
}

@discardableResult
private func speech(
    _ fixture: PanelSearchFixture,
    at offset: TimeInterval,
    segment: Int64? = nil,
    text: String? = nil
) throws -> TranscriptRecord {
    try fixture.context.database.transcripts.insert(
        TranscriptRecord(
            audioSegmentID: segment,
            stream: .mic,
            startedAt: fixture.start.addingTimeInterval(offset),
            endedAt: fixture.start.addingTimeInterval(offset + 4),
            text: text ?? "Fresh words \(Int(offset))"
        )
    )
}

private func removeSpeech(_ fixture: PanelSearchFixture, at offset: TimeInterval) throws {
    _ = try fixture.context.database.transcripts.delete(
        from: fixture.start.addingTimeInterval(offset - 1),
        to: fixture.start.addingTimeInterval(offset + 5)
    )
}

@MainActor
private final class WatchGate {
    var open = false
}

@MainActor @Test func latestShowsNewSpeechAndKeepsTheSelectedRow() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.audio(0)
    try fixture.screen(10)
    let model = await latestPanel(fixture)
    #expect(model.items.count == 2)
    model.move(1)
    let kept = model.items[1].rowKey
    let request = model.request
    let fresh = try speech(fixture, at: 20)

    await model.renewLatest(using: fixture.search)

    #expect(model.items.first?.rowKey == .audio(fresh.id))
    #expect(model.items[model.selection].rowKey == kept)
    #expect(model.request == request)
    #expect(model.completed == request)
    #expect(model.error == nil)
}

@MainActor @Test func latestIgnoresBackdatedScreenRowsAndRepeatedChecks() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.audio(0)
    let model = await latestPanel(fixture)
    let before = model.items.map(\.rowKey)
    try fixture.screen(30)

    await model.renewLatest(using: fixture.search)
    await model.renewLatest(using: fixture.search)

    #expect(model.items.map(\.rowKey) == before)
}

@MainActor @Test func latestNoticesAReusedIdentityAfterEachReplacement() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let first = try speech(fixture, at: 0)
    let model = await latestPanel(fixture)
    #expect(model.items.map(\.time) == [fixture.start])

    try removeSpeech(fixture, at: 0)
    let second = try speech(fixture, at: 50)
    #expect(second.id == first.id)
    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.time) == [fixture.start.addingTimeInterval(50)])

    try removeSpeech(fixture, at: 50)
    let third = try speech(fixture, at: 90)
    #expect(third.id == first.id)
    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.time) == [fixture.start.addingTimeInterval(90)])
    #expect(model.selection == 0)
}

@MainActor @Test func latestDropsDeletedNewestSpeech() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try speech(fixture, at: 0)
    try speech(fixture, at: 10)
    let model = await latestPanel(fixture)
    #expect(model.items.count == 2)
    model.move(1)

    try removeSpeech(fixture, at: 10)
    await model.renewLatest(using: fixture.search)

    #expect(model.items.map(\.time) == [fixture.start])
    #expect(model.selection == 0)
}

@MainActor @Test func latestNeverListsSoundWithoutATranscript() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.audio(0)
    let model = await latestPanel(fixture)
    let before = model.items.map(\.rowKey)
    let segment = try fixture.context.database.audioSegments.insert(
        AudioSegment(
            stream: .mic,
            file: "untranscribed.m4a",
            startedAt: fixture.start.addingTimeInterval(40),
            endedAt: fixture.start.addingTimeInterval(44),
            bytes: 10
        )
    )
    try speech(fixture, at: 40, segment: segment.id, text: "")

    await model.renewLatest(using: fixture.search)

    #expect(model.items.map(\.rowKey) == before)
}

@MainActor @Test func latestWaitsWhileTypingReadingOrPaging() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<45 { try speech(fixture, at: Double(index) * 10) }
    let model = await latestPanel(fixture)
    #expect(model.items.count == 40)

    model.open()
    #expect(model.detail != nil)
    let opened = try speech(fixture, at: 1_000)
    await model.renewLatest(using: fixture.search)
    #expect(model.items.first?.rowKey != .audio(opened.id))
    model.back()
    await model.renewLatest(using: fixture.search)
    #expect(model.items.first?.rowKey == .audio(opened.id))

    let input = model.request
    model.request.query = "planning"
    let typed = model.items.map(\.rowKey)
    model.renew(with: PanelPage(mode: .keyword), for: input, mark: nil)
    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == typed)
    model.request.query = ""
    await model.refresh(model.request, using: fixture.search)

    model.reachedRow(model.items.count - 1)
    await model.loadMore(using: fixture.search)
    let paged = model.items.map(\.rowKey)
    #expect(paged.count > 40)
    model.move(43 - model.selection)
    let chosen = model.items[model.selection].rowKey
    let later = try speech(fixture, at: 2_000)
    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == paged)

    model.presented()
    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == paged)
    #expect(model.items[model.selection].rowKey == chosen)

    let reopened = await latestPanel(fixture)
    #expect(reopened.items.first?.rowKey == .audio(later.id))
}

@MainActor @Test func latestWaitsWhileTheListIsScrolledDown() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try speech(fixture, at: 0)
    try speech(fixture, at: 10)
    let model = await latestPanel(fixture)
    let before = model.items.map(\.rowKey)
    model.marks.viewport = 240
    let fresh = try speech(fixture, at: 20)

    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == before)
    #expect(model.selection == 0)

    model.marks.viewport = 0
    await model.renewLatest(using: fixture.search)
    #expect(model.items.first?.rowKey == .audio(fresh.id))
    #expect(model.items[model.selection].rowKey == before[0])
}

@MainActor @Test(.timeLimit(.minutes(1))) func latestWatchShowsNewSpeechOnlyWhileAllowed()
    async throws
{
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.audio(0)
    let model = await latestPanel(fixture)
    let search = fixture.search

    let gate = WatchGate()
    let watch = Task {
        await model.watchLatest(using: search, every: .milliseconds(20)) { gate.open }
    }
    let hidden = try speech(fixture, at: 60)
    try await Task.sleep(for: .milliseconds(200))
    #expect(model.items.first?.rowKey != .audio(hidden.id))

    gate.open = true
    var seen = false
    for _ in 0..<200 where !seen {
        try await Task.sleep(for: .milliseconds(10))
        seen = model.items.first?.rowKey == .audio(hidden.id)
    }
    watch.cancel()
    await watch.value
    #expect(seen)
}

@MainActor
@Test(
    .enabled(if: ProcessInfo.processInfo.environment["RECALL_LATEST_MEASURE"] == "1"),
    .timeLimit(.minutes(5))
)
func latestMeasuresVisibilityAfterSave() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<20_000 {
        try fixture.context.database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: fixture.start.addingTimeInterval(Double(index)),
                endedAt: fixture.start.addingTimeInterval(Double(index) + 1),
                text: "Filler words \(index % 97)"
            )
        )
    }
    let search = fixture.search
    let clock = ContinuousClock()
    let probes = 200
    let probeStart = clock.now
    for _ in 0..<probes { _ = try await search.newestSpeech() }
    let probeEach = (clock.now - probeStart) / probes

    let model = await latestPanel(fixture)
    func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
    func percentile(_ values: [Double], _ share: Double) -> Double {
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * share).rounded()))]
    }

    var control = 0
    for round in 0..<5 {
        let row = try speech(fixture, at: 30_000 + Double(round) * 10)
        try await Task.sleep(for: .milliseconds(1_500))
        if model.items.first?.rowKey == .audio(row.id) { control += 1 }
    }

    let watch = Task { await model.watchLatest(using: search) }
    var delays: [Double] = []
    for round in 0..<40 {
        try await Task.sleep(for: .milliseconds(Int.random(in: 0..<1_000)))
        let row = try speech(fixture, at: 40_000 + Double(round) * 10)
        let saved = clock.now
        while model.items.first?.rowKey != .audio(row.id) {
            try await Task.sleep(for: .milliseconds(5))
            #expect(clock.now - saved < .seconds(5))
            if clock.now - saved >= .seconds(5) { break }
        }
        delays.append(seconds(clock.now - saved))
    }
    watch.cancel()
    await watch.value
    print(
        "LATEST_MEASURE rows=20000 probe_ms=\(seconds(probeEach) * 1_000)"
            + " control_visible=\(control)/5"
            + " samples=\(delays.count) p50_s=\(percentile(delays, 0.5))"
            + " p95_s=\(percentile(delays, 0.95)) max_s=\(delays.max() ?? 0)"
    )
    #expect(control == 0)
    #expect(percentile(delays, 0.95) < 1.5)
}

@MainActor @Test func latestKeepsMarkedRowsUntilTheMarksClear() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try speech(fixture, at: 0)
    try speech(fixture, at: 10)
    let model = await latestPanel(fixture)
    model.marks.toggle(at: 1)
    #expect(!model.marks.selection.isEmpty)
    let before = model.items.map(\.rowKey)
    let fresh = try speech(fixture, at: 20)

    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == before)

    model.marks.toggle(at: 1)
    #expect(model.marks.selection.isEmpty)
    await model.renewLatest(using: fixture.search)
    #expect(model.items.first?.rowKey == .audio(fresh.id))
}

@MainActor @Test func latestWaitsWhenTheSelectedRowWouldLeaveTheView() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<8 { try speech(fixture, at: Double(index) * 10) }
    let model = await latestPanel(fixture)
    let layout = SearchRowLayout()
    model.marks.viewport = 0
    model.marks.viewportHeight = layout.frame(3, width: 0).maxY
    model.move(3)
    let kept = model.items[model.selection].rowKey
    let before = model.items.map(\.rowKey)
    let fresh = try speech(fixture, at: 500)

    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == before)
    #expect(model.selection == 3)

    model.move(-1)
    await model.renewLatest(using: fixture.search)
    #expect(model.items.first?.rowKey == .audio(fresh.id))
    #expect(model.selection == 3)
    #expect(model.items[model.selection].rowKey == before[2])
    #expect(kept == before[3])
}

@MainActor @Test func latestFollowsTheTopWhenTheFirstRowWouldLeaveTheView() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try speech(fixture, at: 0)
    let model = await latestPanel(fixture)
    model.marks.viewport = 0
    model.marks.viewportHeight = SearchRowLayout().frame(1, width: 0).maxY
    #expect(model.selection == 0)
    for index in 1...5 { try speech(fixture, at: Double(index) * 10) }

    await model.renewLatest(using: fixture.search)

    #expect(model.items.count == 6)
    #expect(model.selection == 0)
    #expect(model.items.first?.time == fixture.start.addingTimeInterval(50))
}
