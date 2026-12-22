import AppKit
import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallServer
import RecallStorage
import RecallTestSupport
import SwiftUI
import Testing

@testable import RecallApp

@MainActor
private func arrivalsPanel(
    _ fixture: PanelSearchFixture,
    using search: PanelSearch? = nil
) async -> SearchPanelModel {
    let search = search ?? fixture.search
    let model = SearchPanelModel()
    var state = MenuState()
    state.isDatabaseOpen = true
    model.update(state, search: search)
    await model.refresh(model.request, using: search)
    return model
}

@discardableResult
private func said(
    _ fixture: PanelSearchFixture,
    at offset: TimeInterval,
    text: String? = nil
) throws -> TranscriptRecord {
    try fixture.context.database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: fixture.start.addingTimeInterval(offset),
            endedAt: fixture.start.addingTimeInterval(offset + 4),
            text: text ?? "Fresh words \(Int(offset))"
        )
    )
}

private func screenNow(
    _ fixture: PanelSearchFixture,
    app: String = "Browser",
    text: String = "Quarterly budget spreadsheet with vendor totals"
) throws {
    try fixture.screen(Date().timeIntervalSince(fixture.start) - 2, app: app, text: text)
}

private func isScreen(_ item: SearchItem) -> Bool {
    if case .screen = item.source { true } else { false }
}

@MainActor
private func loadPage(_ model: SearchPanelModel, _ fixture: PanelSearchFixture) async {
    model.reachedRow(model.items.count - 1)
    await model.loadMore(using: fixture.search)
}

@MainActor
private func scrollDown(_ model: SearchPanelModel, to offset: CGFloat = 240) {
    model.marks.viewport = offset
    model.marks.settled()
}

@MainActor @Test func latestOffersArrivalsWhileScrolledAndShowsThemOnRequest() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<3 { try said(fixture, at: Double(index) * 10) }
    let model = await arrivalsPanel(fixture)
    #expect(model.latestOffer == nil)
    scrollDown(model)
    #expect(model.latestOffer == .top)
    model.move(1)
    let before = model.items.map(\.rowKey)
    try said(fixture, at: 100)
    let newest = try said(fixture, at: 110)
    try screenNow(fixture)

    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == before)
    #expect(model.selection == 1)
    #expect(model.marks.viewport == 240)
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 3)))

    model.requestLatest()
    #expect(model.latestDemand != nil)
    await model.showLatest(using: fixture.search)
    #expect(model.latestDemand == nil)
    #expect(model.items.count == 6)
    #expect(model.items.first.map(isScreen) == true)
    #expect(model.items.dropFirst().first?.rowKey == .audio(newest.id))
    #expect(model.selection == 0)
    #expect(model.marks.viewport == 0)
    #expect(model.latestOffer == nil)
}

@MainActor @Test func latestReturnsToLiveFromSeveralPagesDown() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<130 { try said(fixture, at: Double(index) * 10) }
    let model = await arrivalsPanel(fixture)
    await loadPage(model, fixture)
    await loadPage(model, fixture)
    #expect(model.items.count == 120)
    model.move(100)
    scrollDown(model, to: 6_000)
    #expect(model.latestOffer == .top)
    let paged = model.items.map(\.rowKey)
    let fresh = try said(fixture, at: 5_000)

    await model.renewLatest(using: fixture.search)
    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == paged)
    #expect(model.selection == 100)
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 1)))

    model.requestLatest()
    await model.showLatest(using: fixture.search)
    #expect(model.items.count == 40)
    #expect(model.items.first?.rowKey == .audio(fresh.id))
    #expect(model.hasMore)
    #expect(model.selection == 0)
    #expect(model.latestOffer == nil)

    let later = try said(fixture, at: 6_000)
    await model.renewLatest(using: fixture.search)
    #expect(model.items.first?.rowKey == .audio(later.id))
}

@MainActor @Test func latestKeepsMarksAndLoadedPagesWhenArrivalsAreShown() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<130 { try said(fixture, at: Double(index) * 10) }
    let model = await arrivalsPanel(fixture)
    await loadPage(model, fixture)
    #expect(model.items.count == 80)
    model.marks.toggle(at: 2)
    model.marks.toggle(at: 70)
    let paged = model.items.map(\.rowKey)
    let fresh = try said(fixture, at: 5_000)

    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == paged)
    #expect(model.marks.selection.count == 2)
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 1)))

    model.requestLatest()
    await model.showLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == [PanelRowKey.audio(fresh.id)] + paged)
    #expect(model.marks.selection.count == 2)
    #expect(model.marks.isMarked(3))
    #expect(model.marks.isMarked(71))
    #expect(model.marks.rejected == 0)
    #expect(model.latestOffer == nil)
    #expect(model.hasMore)

    await loadPage(model, fixture)
    #expect(model.items.count == 121)
    #expect(Set(model.items.map(\.rowKey)).count == 121)
}

@MainActor @Test func latestJoinsManyArrivalsOntoMarkedRowsWithoutAGap() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<60 { try said(fixture, at: Double(index) * 10) }
    let model = await arrivalsPanel(fixture)
    #expect(model.items.count == 40)
    model.marks.toggle(at: 5)
    let kept = model.items.map(\.rowKey)
    for index in 0..<90 { try said(fixture, at: 1_000 + Double(index) * 10) }

    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == kept)
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 40, more: true)))

    model.requestLatest()
    await model.showLatest(using: fixture.search)
    #expect(model.items.count == 130)
    #expect(Array(model.items.map(\.rowKey).suffix(40)) == kept)
    #expect(model.items.map(\.time) == model.items.map(\.time).sorted(by: >))
    #expect(model.marks.isMarked(95))
    #expect(model.marks.selection.count == 1)

    await loadPage(model, fixture)
    #expect(model.items.count == 150)
    #expect(Set(model.items.map(\.rowKey)).count == 150)
}

@MainActor @Test func latestOffersNothingForDuplicateHiddenOrDeletedRecords() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let search = guardedSearch(fixture, hiding: ShareFilter(bundleIDs: ["test.Vault"]))
    try said(fixture, at: 0, text: "We should ship the planning notes today")
    try said(fixture, at: 10)
    let model = await arrivalsPanel(fixture, using: search)
    scrollDown(model)
    let before = model.items.map(\.rowKey)

    try said(fixture, at: 20, text: "We should ship the planning notes today")
    await model.renewLatest(using: search)
    #expect(model.latestOffer == .top)

    try screenNow(fixture, app: "Vault")
    await model.renewLatest(using: search)
    #expect(model.latestOffer == .top)
    let open = try await fixture.search.latestMark(model.request)
    let guarded = try await search.latestMark(model.request)
    #expect(open.screen != nil)
    #expect(guarded.screen == nil)

    try said(fixture, at: 30)
    await model.renewLatest(using: search)
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 1)))
    _ = try fixture.context.database.transcripts.delete(
        from: fixture.start.addingTimeInterval(29),
        to: fixture.start.addingTimeInterval(35)
    )
    await model.renewLatest(using: search)
    #expect(model.latestOffer == .top)
    #expect(model.items.map(\.rowKey) == before)
}

@Test func latestMarkChangesOnlyForRecordsTheListWouldShow() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.audio(0)
    let search = fixture.search
    let all = RecallKit.SearchRequest(query: "", limit: 40)
    var speechOnly = all
    speechOnly.kind = .audio
    var editor = all
    editor.app = "Editor"

    let first = try await search.latestMark(all)
    let repeated = try await search.latestMark(all)
    let quiet = try await search.latestMark(speechOnly)
    let other = try await search.latestMark(editor)
    #expect(first.screen == nil)
    #expect(first.speech != nil)
    #expect(repeated == first)
    #expect(other == LatestMark())

    try screenNow(fixture)
    let second = try await search.latestMark(all)
    let settled = try await search.latestMark(all)
    let stillQuiet = try await search.latestMark(speechOnly)
    let stillOther = try await search.latestMark(editor)
    #expect(second.screen != nil)
    #expect(second.speech == first.speech)
    #expect(settled == second)
    #expect(stillQuiet == quiet)
    #expect(stillOther == other)
}

@MainActor @Test func latestShowsANewScreenRecordAtTheTop() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.audio(0)
    let model = await arrivalsPanel(fixture)
    let before = model.items.map(\.rowKey)
    try screenNow(fixture)

    await model.renewLatest(using: fixture.search)

    #expect(model.items.count == 2)
    #expect(model.items.first.map(isScreen) == true)
    #expect(model.items.last?.rowKey == before.first)
    #expect(model.latestOffer == nil)
}

@MainActor @Test func latestLeavesAnOpenDragAlone() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<3 { try said(fixture, at: Double(index) * 10) }
    let model = await arrivalsPanel(fixture)
    model.marks.pointerDown(row: 0, modifiers: [])
    model.marks.pointerMoved(row: 1, exceeded: true)
    #expect(model.marks.isDragging)
    let before = model.items.map(\.rowKey)
    let dragged = model.marks.selection
    try said(fixture, at: 100)

    await model.renewLatest(using: fixture.search)
    model.requestLatest()
    #expect(model.items.map(\.rowKey) == before)
    #expect(model.marks.selection == dragged)
    #expect(model.latestOffer == nil)
    #expect(model.latestDemand == nil)

    _ = model.marks.pointerUp(row: 1)
    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == before)
    #expect(model.marks.selection.count == 2)
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 1)))
}

@MainActor @Test func latestJumpScrollsTheListBackToTheTop() async throws {
    let stage = try await PagedStage(hosted: false, screens: 60)
    defer { stage.close() }
    try await stage.settle()
    #expect(!stage.marks.away)
    stage.scroll(to: 400)
    try await stage.settle()
    #expect(stage.offset == 400)
    #expect(stage.marks.away)
    #expect(stage.model.latestOffer == .top)

    stage.model.requestLatest()
    await stage.model.showLatest(using: stage.search)
    try await stage.settle()
    #expect(stage.offset == 0)
    #expect(!stage.marks.away)
    #expect(stage.model.latestOffer == nil)
}

@MainActor
private func markedPanel(
    _ fixture: PanelSearchFixture,
    arrivals: Int
) async throws -> SearchPanelModel {
    for index in 0..<60 { try said(fixture, at: Double(index) * 10) }
    let model = await arrivalsPanel(fixture)
    model.marks.toggle(at: 5)
    for index in 0..<arrivals { try said(fixture, at: 10_000 + Double(index) * 10) }
    await model.renewLatest(using: fixture.search)
    return model
}

@MainActor
private func expectJoined(_ model: SearchPanelModel, count: Int, kept: [PanelRowKey]) {
    let keys = model.items.map(\.rowKey)
    #expect(keys.count == count)
    #expect(Set(keys).count == count)
    #expect(Array(keys.suffix(kept.count)) == kept)
    #expect(model.items.map(\.time) == model.items.map(\.time).sorted(by: >))
    #expect(model.latestDemand == nil)
    #expect(!model.latestFailed)
    #expect(model.latestOffer == nil)
}

private func guardedSearch(
    _ fixture: PanelSearchFixture,
    hiding filter: ShareFilter
) -> PanelSearch {
    let folder = fixture.context.dataDirectory
    let guarded = fixture.context.database.hiding(filter)
    return PanelSearch(
        context: CaptureContext(
            config: RecallConfig(dataDirectory: folder),
            hardware: .heavy,
            database: guarded,
            mediaFiles: LazyMediaFiles {
                try EncryptedFileStore(dataDirectory: folder, key: DatabaseKey.random())
            }
        ),
        search: ServiceSearch(database: guarded, engine: nil)
    )
}

private func brokenSearch(_ fixture: PanelSearchFixture) -> PanelSearch {
    let never = Date(timeIntervalSinceReferenceDate: .nan)
    return guardedSearch(
        fixture,
        hiding: ShareFilter(
            intervals: [AppHideInterval(bundleID: "test.none", start: never, end: never)]
        )
    )
}

private func removeSpeech(
    _ fixture: PanelSearchFixture,
    from first: TimeInterval,
    through last: TimeInterval
) throws {
    _ = try fixture.context.database.transcripts.delete(
        from: fixture.start.addingTimeInterval(first - 1),
        to: fixture.start.addingTimeInterval(last + 5)
    )
}

@MainActor
private func stopAfterTwoPages(_ model: SearchPanelModel, using search: PanelSearch) async {
    let steps = Steps()
    model.requestLatest()
    await model.showLatest(using: search) {
        steps.count += 1
        if steps.count == 3 { model.requestLatest() }
        return true
    }
    #expect(steps.count == 3)
    #expect(model.latestDemand == nil)
}

@MainActor
private final class Steps {
    var count = 0
    var task: Task<Void, Never>?
}

@MainActor @Test func latestJoinsFarMoreArrivalsThanAFewPagesOntoMarkedRows() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let model = try await markedPanel(fixture, arrivals: 500)
    let kept = model.items.map(\.rowKey)
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 40, more: true)))

    model.requestLatest()
    await model.showLatest(using: fixture.search)

    expectJoined(model, count: 540, kept: kept)
    #expect(model.marks.isMarked(505))
    #expect(model.marks.selection.count == 1)
    #expect(model.marks.rejected == 0)
    #expect(model.selection == 0)
    await loadPage(model, fixture)
    #expect(model.items.count == 560)
    #expect(Set(model.items.map(\.rowKey)).count == 560)
}

@MainActor @Test func latestDropsDeletedLoadedRowsAndKeepsTheOtherMarks() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<60 { try said(fixture, at: Double(index) * 10) }
    let model = await arrivalsPanel(fixture)
    model.marks.toggle(at: 0)
    model.marks.toggle(at: 5)
    let kept = model.items.map(\.rowKey)
    try removeSpeech(fixture, from: 580, through: 590)
    for index in 0..<100 { try said(fixture, at: 10_000 + Double(index) * 10) }
    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == kept)
    #expect(model.marks.selection.count == 2)

    model.requestLatest()
    await model.showLatest(using: fixture.search)

    expectJoined(model, count: 138, kept: Array(kept.dropFirst(2)))
    #expect(model.marks.isMarked(103))
    #expect(model.marks.selection.count == 1)
    #expect(model.marks.rejected == 0)
    #expect(model.marks.withdrawn == 1)
    #expect(model.marks.withdrawnNotice == "1 moment is no longer available and was deselected")
    let handed = model.marks.handoff(context: fixture.context) { _ in true }
    #expect(handed?.items.map(\.rowKey) == [kept[5]])

    model.marks.toggle(at: 110)
    #expect(model.marks.withdrawn == 0)
    #expect(model.marks.withdrawnNotice == nil)
}

@MainActor @Test func latestDeselectsAMarkedRowWhoseRecordChanged() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(-100, text: "ticket alpha")
    for index in 0..<3 { try said(fixture, at: Double(index) * 10) }
    let model = await arrivalsPanel(fixture)
    #expect(model.items.count == 4)
    guard case .screen(let found) = model.items.last?.source else {
        Issue.record("Expected the screen record last")
        return
    }
    model.marks.toggle(at: 1)
    model.marks.toggle(at: 3)
    let steady = model.items[1].rowKey
    var edited = found
    edited.windowTitle = "Renamed"
    edited.updatedAt = found.timestamp.addingTimeInterval(30)
    try fixture.context.database.moments.update(edited)
    try said(fixture, at: 100)
    await model.renewLatest(using: fixture.search)
    #expect(model.marks.selection.count == 2)

    model.requestLatest()
    await model.showLatest(using: fixture.search)

    #expect(model.items.count == 5)
    guard case .screen(let shown) = model.items.last?.source else {
        Issue.record("Expected the screen record last")
        return
    }
    #expect(shown.windowTitle == "Renamed")
    #expect(model.marks.rejected == 1)
    #expect(model.marks.withdrawn == 0)
    #expect(model.marks.isMarked(2))
    #expect(model.marks.selection.count == 1)
    let handed = model.marks.handoff(context: fixture.context) { _ in true }
    #expect(handed?.items.map(\.rowKey) == [steady])

    try removeSpeech(fixture, from: 10, through: 10)
    try said(fixture, at: 200)
    await model.renewLatest(using: fixture.search)
    model.requestLatest()
    await model.showLatest(using: fixture.search)

    #expect(model.items.count == 5)
    #expect(model.items.first?.time == fixture.start.addingTimeInterval(200))
    #expect(model.marks.selection.isEmpty)
    #expect(model.marks.rejected == 0)
    #expect(
        model.marks.withdrawnNotice
            == "2 moments changed or are no longer available and were deselected"
    )
    let nothing = model.marks.handoff(context: fixture.context) { _ in true }
    #expect(nothing == nil)
}

@MainActor @Test func latestNeverShowsABufferedRecordDeletedOrHiddenSinceItWasRead() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let model = try await markedPanel(fixture, arrivals: 200)
    try screenNow(fixture, app: "Vault", text: "vault ledger")
    let kept = model.items.map(\.rowKey)
    await stopAfterTwoPages(model, using: fixture.search)
    #expect(model.items.map(\.rowKey) == kept)

    try removeSpeech(fixture, from: 11_900, through: 11_940)
    let guarded = guardedSearch(fixture, hiding: ShareFilter(bundleIDs: ["test.Vault"]))
    model.requestLatest()
    await model.showLatest(using: guarded)

    expectJoined(model, count: 235, kept: kept)
    #expect(!model.items.contains(where: isScreen))
    let removed =
        fixture.start.addingTimeInterval(11_900)...fixture.start.addingTimeInterval(11_940)
    #expect(!model.items.contains { removed.contains($0.time) })
    #expect(model.marks.isMarked(200))
    #expect(model.marks.selection.count == 1)
}

@MainActor @Test func latestCountsAndShowsARecordThatReusesADeletedRowsIdentity() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<3 { try said(fixture, at: Double(index) * 10) }
    let model = await arrivalsPanel(fixture)
    scrollDown(model)
    let gone = model.items.first?.rowKey
    try removeSpeech(fixture, from: 20, through: 20)
    let reused = try said(fixture, at: 100)
    #expect(PanelRowKey.audio(reused.id) == gone)

    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.time) == [20, 10, 0].map { fixture.start.addingTimeInterval($0) })
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 1)))

    model.marks.toggle(at: 0)
    model.marks.toggle(at: 1)
    model.requestLatest()
    await model.showLatest(using: fixture.search)
    #expect(model.items.map(\.time) == [100, 10, 0].map { fixture.start.addingTimeInterval($0) })
    #expect(!model.marks.isMarked(0))
    #expect(model.marks.isMarked(1))
    #expect(model.marks.selection.count == 1)
    #expect(model.marks.rejected == 0)
    #expect(model.marks.withdrawn == 1)
    #expect(model.latestOffer == nil)
}

@MainActor @Test func latestReadsAFreshPageWhenMarksClearAfterAStoppedLoad() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let model = try await markedPanel(fixture, arrivals: 200)
    await stopAfterTwoPages(model, using: fixture.search)
    model.marks.toggle(at: 5)
    #expect(model.marks.selection.isEmpty)
    try removeSpeech(fixture, from: 11_990, through: 11_990)

    model.requestLatest()
    await model.showLatest(using: fixture.search)

    #expect(model.items.count == 40)
    #expect(model.items.first?.time == fixture.start.addingTimeInterval(11_980))
    #expect(model.hasMore)
    #expect(model.latestDemand == nil)
    #expect(model.latestOffer == nil)
}

@MainActor @Test func latestStopsForAPressThatStartsWhileArrivalsLoad() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let model = try await markedPanel(fixture, arrivals: 200)
    let kept = model.items.map(\.rowKey)
    let steps = Steps()

    model.requestLatest()
    await model.showLatest(using: fixture.search) {
        steps.count += 1
        if steps.count == 3 { model.marks.pointerDown(row: 2, modifiers: [.command]) }
        return true
    }
    #expect(model.marks.isDragging)
    #expect(model.items.map(\.rowKey) == kept)
    #expect(model.marks.selection.count == 2)
    #expect(model.latestDemand == nil)
    #expect(model.latestOffer == nil)

    _ = model.marks.pointerUp(row: 2)
    await model.renewLatest(using: fixture.search)
    #expect(model.items.map(\.rowKey) == kept)
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 40, more: true)))

    model.requestLatest()
    await model.showLatest(using: fixture.search)
    expectJoined(model, count: 240, kept: kept)
    #expect(model.marks.isMarked(202))
    #expect(model.marks.isMarked(205))
    #expect(model.marks.selection.count == 2)
}

@MainActor @Test func latestOffersARetryAfterAFailedLoadAndContinuesFromThere() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<130 { try fixture.screen(Double(index) * 10 - 20_000, text: "ticket\(index)") }
    let model = try await markedPanel(fixture, arrivals: 200)
    let kept = model.items.map(\.rowKey)
    let broken = brokenSearch(fixture)
    let request = model.request
    await #expect(throws: (any Error).self) { _ = try await broken.page(request) }

    model.requestLatest()
    await model.showLatest(using: broken)
    #expect(model.latestOffer == .failed)
    #expect(model.latestDemand == nil)
    #expect(model.items.map(\.rowKey) == kept)

    let steps = Steps()
    model.requestLatest()
    #expect(model.latestDemand != nil)
    await model.showLatest(using: fixture.search) {
        steps.count += 1
        if steps.count == 3 {
            #expect(model.latestOffer == .loading(40))
            model.requestLatest()
        }
        return true
    }
    #expect(steps.count == 3)
    #expect(model.latestDemand == nil)
    #expect(model.items.map(\.rowKey) == kept)
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 40, more: true)))

    model.requestLatest()
    await model.showLatest(using: broken)
    #expect(model.latestOffer == .failed)
    #expect(model.items.map(\.rowKey) == kept)
    #expect(model.marks.selection.count == 1)

    model.requestLatest()
    await model.showLatest(using: fixture.search)
    expectJoined(model, count: 240, kept: kept)
    #expect(model.marks.isMarked(205))
}

@MainActor @Test func latestDropsALoadOvertakenByANewSearchAndResumesLater() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let model = try await markedPanel(fixture, arrivals: 200)
    let kept = model.items.map(\.rowKey)
    let steps = Steps()

    model.requestLatest()
    await model.showLatest(using: fixture.search) {
        steps.count += 1
        if steps.count == 3 { model.request.query = "planning" }
        return true
    }
    #expect(steps.count == 3)
    #expect(model.latestDemand == nil)
    #expect(model.items.map(\.rowKey) == kept)
    #expect(model.latestOffer == nil)

    model.request.query = ""
    #expect(model.items.map(\.rowKey) == kept)
    #expect(model.marks.selection.count == 1)
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 40, more: true)))
    model.requestLatest()
    await model.showLatest(using: fixture.search)
    expectJoined(model, count: 240, kept: kept)
    #expect(model.marks.isMarked(205))
}

@MainActor @Test func latestKeepsLoadedPagesWhenALoadIsCancelledAndFinishesLater() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let model = try await markedPanel(fixture, arrivals: 200)
    let kept = model.items.map(\.rowKey)
    let search = fixture.search
    let steps = Steps()

    model.requestLatest()
    let load = Task {
        await model.showLatest(using: search) {
            steps.count += 1
            if steps.count == 3 { steps.task?.cancel() }
            return true
        }
    }
    steps.task = load
    await load.value
    #expect(steps.count == 3)
    #expect(model.latestDemand == nil)
    #expect(!model.latestFailed)
    #expect(model.items.map(\.rowKey) == kept)
    #expect(model.marks.selection.count == 1)
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 40, more: true)))

    await loadPage(model, fixture)
    let older = model.items.map(\.rowKey)
    #expect(older.count == 60)
    let reads = Steps()
    for _ in 0..<5 {
        await model.renewLatest(using: search) {
            reads.count += 1
            return true
        }
    }
    #expect(reads.count == 0)

    model.requestLatest()
    await model.showLatest(using: search)
    expectJoined(model, count: 260, kept: older)
    #expect(model.marks.isMarked(205))
}

@MainActor @Test func latestReadsThePageAgainOnlyWhenSomethingArrives() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<3 { try said(fixture, at: Double(index) * 10) }
    let model = await arrivalsPanel(fixture)
    let search = fixture.search
    let reads = Steps()
    func tick() async {
        await model.renewLatest(using: search) {
            reads.count += 1
            return true
        }
    }
    for _ in 0..<5 { await tick() }
    #expect(reads.count == 0)

    scrollDown(model)
    try said(fixture, at: 100)
    for _ in 0..<5 { await tick() }
    #expect(reads.count == 1)
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 1)))

    model.marks.toggle(at: 1)
    model.requestLatest()
    await model.showLatest(using: search)
    #expect(model.items.count == 4)
    for _ in 0..<5 { await tick() }
    #expect(reads.count == 1)

    try said(fixture, at: 110)
    for _ in 0..<5 { await tick() }
    #expect(reads.count == 2)
    #expect(model.latestOffer == .arrivals(LatestArrivals(count: 1)))
}

@MainActor @Test func latestSpacesOutReadsThatOnlyNewScreenRecordsAskFor() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.audio(0)
    let model = await arrivalsPanel(fixture)
    model.screenPause = .seconds(60)
    let search = fixture.search
    let reads = Steps()
    func tick() async {
        await model.renewLatest(using: search) {
            reads.count += 1
            return true
        }
    }
    try screenNow(fixture, text: "alpha")
    await tick()
    #expect(reads.count == 1)
    #expect(model.items.count == 2)

    try fixture.screen(Date().timeIntervalSince(fixture.start) - 1, text: "bravo")
    await tick()
    await tick()
    #expect(reads.count == 1)
    #expect(model.items.count == 2)
    let spoken = try said(fixture, at: 50)
    await tick()
    #expect(reads.count == 2)
    #expect(model.items.count == 4)
    #expect(model.items.contains { $0.rowKey == .audio(spoken.id) })

    try fixture.screen(Date().timeIntervalSince(fixture.start), text: "charlie")
    await tick()
    #expect(reads.count == 2)
    model.screenPause = .zero
    await tick()
    #expect(reads.count == 3)
    #expect(model.items.count == 5)
}

@MainActor @Test func latestDoesNotCountOlderRowsWhenTheShownTopWasDeleted() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<120 { try said(fixture, at: Double(index) * 10) }
    let model = await arrivalsPanel(fixture)
    scrollDown(model)
    let before = model.items.map(\.rowKey)
    _ = try fixture.context.database.transcripts.delete(
        from: fixture.start.addingTimeInterval(795),
        to: fixture.start.addingTimeInterval(1_200)
    )

    await model.renewLatest(using: fixture.search)

    #expect(model.items.map(\.rowKey) == before)
    #expect(model.latestOffer == .top)
}

@MainActor @Test func latestPillSitsInTheListHeaderWithoutChangingItsHeight() {
    func height(_ offer: SearchPanelModel.LatestOffer?) -> CGFloat {
        let header = SearchListHeader(title: "Latest moments · Past week", offer: offer)
        return NSHostingView(rootView: header.frame(width: 674)).fittingSize.height
    }
    let plain = height(nil)
    #expect(plain > 0)
    #expect((SearchLatestPill.height - plain) / 2 <= 5)
    let offers: [SearchPanelModel.LatestOffer] = [
        .top, .arrivals(LatestArrivals(count: 12, more: true)), .loading(120), .failed,
    ]
    for offer in offers { #expect(height(offer) == plain) }
    let dragging = SearchListHeader(title: "Latest moments · Past week", summary: "3 selected")
    #expect(NSHostingView(rootView: dragging.frame(width: 674)).fittingSize.height == plain)
}

@MainActor @Test func latestPillLeavesTheListAndItsRowsWhereTheyWere() async throws {
    let stage = try await PagedStage(hosted: true, screens: 60)
    defer { stage.close() }
    try await stage.settle()
    let content = try #require(stage.window.contentView)
    let scroll = try #require(stage.rows.enclosingScrollView)
    func hit(_ point: NSPoint) -> NSView? {
        content.hitTest(content.superview?.convert(point, from: nil) ?? point)
    }
    let before = scroll.convert(scroll.bounds, to: nil)
    #expect(stage.model.latestOffer == nil)

    stage.scroll(to: 400)
    try await stage.settle()
    #expect(stage.model.latestOffer == .top)
    for _ in 0..<12 {
        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(25))
    }

    let after = scroll.convert(scroll.bounds, to: nil)
    #expect(after == before)
    #expect(stage.offset == 400)
    #expect(hit(NSPoint(x: after.midX, y: after.maxY - 18)) === stage.rows)
    #expect(hit(NSPoint(x: after.midX, y: after.midY)) === stage.rows)
    #expect(hit(NSPoint(x: after.maxX - 53, y: after.maxY + 13)) !== stage.rows)
}

@MainActor @Test func latestPillNamesWhatItWillShow() {
    #expect(SearchLatestPill.title(.loading(80)) == "Loading 80…")
    #expect(SearchLatestPill.title(.failed) == "Try again")
    #expect(SearchLatestPill.title(.top) == "Latest")
    #expect(SearchLatestPill.title(.arrivals(LatestArrivals(count: 3))) == "3 new")
    #expect(SearchLatestPill.title(.arrivals(LatestArrivals(count: 40, more: true))) == "40+ new")
    #expect(SearchLatestPill.detail(.arrivals(LatestArrivals(count: 1))) == "Show 1 new moment")
    #expect(
        SearchLatestPill.detail(.arrivals(LatestArrivals(count: 40, more: true)))
            == "Show 40 or more new moments"
    )
}

@MainActor @Test func theChosenResultStaysWhenANewerCopyWouldReplaceIt() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(-60, app: "Browser", text: "Quarterly budget spreadsheet")
    for index in 0..<3 { try said(fixture, at: Double(index) * 10) }
    let model = await arrivalsPanel(fixture)
    let row = try #require(model.items.firstIndex(where: isScreen))
    #expect(row > 0)
    model.selection = row
    let chosen = model.items[row].rowKey
    try screenNow(fixture, text: "Quarterly budget spreadsheet")

    await model.renewLatest(using: fixture.search)
    #expect(model.items[model.selection].rowKey == chosen)

    model.selection = 0
    await model.renewLatest(using: fixture.search)
    #expect(!model.items.contains { $0.rowKey == chosen })
}

@MainActor @Test func keysWaitWhenTheChosenResultWasDeleted() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<4 { try said(fixture, at: Double(index) * 10) }
    let board = NSPasteboard(name: NSPasteboard.Name("recall-arrivals-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let model = await arrivalsPanel(fixture)
    model.access = { true }
    model.clipboard = { board }
    var now: TimeInterval = 100
    model.clock = { now }
    model.selection = 2
    let chosen = model.items[2].rowKey
    try fixture.context.database.transcripts.delete(
        from: fixture.start.addingTimeInterval(9),
        to: fixture.start.addingTimeInterval(15)
    )
    try said(fixture, at: 100)
    await model.renewLatest(using: fixture.search)
    #expect(!model.items.contains { $0.rowKey == chosen })

    #expect(!model.copyText())
    model.open()
    model.openTimeline()
    #expect(model.detail == nil && model.timeline == nil)
    #expect(model.copied?.worked == false)
    now += SearchPanelModel.selectionGrace
    #expect(model.copyText())
    #expect(board.string(forType: .string) == model.items[model.selection].text)
}

@MainActor @Test func keysWaitWhenArrivalsPushTheFirstResultOutOfSight() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<4 { try said(fixture, at: Double(index) * 10) }
    let board = NSPasteboard(name: NSPasteboard.Name("recall-arrivals-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let model = await arrivalsPanel(fixture)
    model.access = { true }
    model.clipboard = { board }
    var now: TimeInterval = 100
    model.clock = { now }
    model.marks.viewportHeight = SearchRowLayout().rowsHeight(2)
    let first = model.items[0].rowKey
    for index in 0..<3 { try said(fixture, at: 100 + Double(index) * 10) }
    await model.renewLatest(using: fixture.search)
    #expect(model.selection == 0 && model.items[0].rowKey != first)
    #expect(model.items.contains { $0.rowKey == first })

    #expect(!model.copyText())
    model.open()
    #expect(model.detail == nil)
    now += SearchPanelModel.selectionGrace
    #expect(model.copyText())
}
