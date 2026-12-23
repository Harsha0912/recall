import AppKit
import Foundation
import Observation
import RecallCore
import RecallKit
import RecallProcessTestSupport
import RecallStorage
import Testing
import os

@testable import RecallApp
@testable import RecallAudio

enum Cleanup: String, CaseIterable, Sendable {
    case recent, range, age

    var goneWord: String { self == .recent ? "garden" : "cedar" }
    var keptWord: String { self == .recent ? "cedar" : "garden" }
    var goneStart: TimeInterval { self == .recent ? 300 : 0 }

    func run(in fixture: TimelineFixture) throws {
        let context = fixture.context
        let media = MediaFolder(dataDirectory: context.dataDirectory)
        switch self {
        case .recent:
            _ = try RecentDeleter(database: context.database, mediaFolder: media)
                .deleteLast(minutes: 1, now: fixture.start.addingTimeInterval(330))
        case .range:
            _ = try context.database.deleteRecords(
                from: fixture.start.addingTimeInterval(-1),
                to: fixture.start.addingTimeInterval(20)
            )
        case .age:
            _ = try RetentionJob(
                database: context.database,
                mediaFolder: media,
                policy: RetentionPolicy(videoDays: 1, audioDays: 1, textDays: 1)
            ).run(now: fixture.start.addingTimeInterval(86_400 + 100))
        }
    }
}

private final class Pace: Sendable {
    private let isHeld = OSAllocatedUnfairLock(initialState: false)

    var step: TimeInterval { isHeld.withLock { $0 } ? 0 : 0.02 }

    func hold() { isHeld.withLock { $0 = true } }
}

@MainActor
private struct OpenTimeline {
    let pace = Pace()
    let fixture: TimelineFixture
    let items: [SearchItem]
    let sounds = SilentSounds()
    let player: TimelinePlayerModel

    init(seconds: TimeInterval? = nil) async throws {
        let fixture = try TimelineFixture()
        self.fixture = fixture
        var items: [SearchItem] = []
        for (offset, word) in [(0.0, "cedar"), (300, "garden")] {
            items.append(
                try fixture.moment(offset, updated: offset + 9, text: "\(word) page")
            )
            try await fixture.movie(offset + 1, first: 0xFFFF_0000, second: 0xFF00_00FF)
            let tape = try fixture.recording(offset, seconds: 10)
            items.append(
                try fixture.speech(offset + 0.5, length: 9, segment: tape, text: "\(word) talk")
            )
        }
        self.items = items
        let now = fixture.start.addingTimeInterval(seconds == nil ? 7_200 : 320)
        player = TimelinePlayerModel(
            makeSound: sounds.make,
            gate: PreviewAudioGate(),
            tick: { [pace] in
                try await Task.sleep(for: .milliseconds(20))
                return pace.step
            },
            cleanupDelay: .milliseconds(100),
            now: { now }
        )
        if let seconds { player.configureRecent(seconds: seconds) }
    }

    func at(_ offset: TimeInterval) -> Date { fixture.start.addingTimeInterval(offset) }

    func holds(_ word: String) -> [String] {
        guard let evidence = player.evidence else { return [] }
        var found = evidence.lines.filter { ($0.text + $0.gist).contains(word) }
            .map { _ in "line" }
        for period in evidence.selection.periods {
            switch period.item.source {
            case .screen(let moment) where moment.text.contains(word): found.append("screen text")
            case .audio(let record) where record.text.contains(word): found.append("speech text")
            default: break
            }
        }
        if evidence.speech.values.contains(where: { $0.record.text.contains(word) }) {
            found.append("speech clip")
        }
        return found
    }

    func pictures(from offset: TimeInterval) -> Bool {
        let span = at(offset)...at(offset + 20)
        if let frame = player.frame, player.image != nil {
            return span.contains(frame.record.capturedAt)
        }
        return player.held.map { span.contains($0.time) } ?? false
    }
}

@MainActor @Test(.timeLimit(.minutes(10)), arguments: Cleanup.allCases, [false, true])
func anOpenTimelineLetsGoOfWhatACleanupRemoves(cleanup: Cleanup, playing: Bool) async throws {
    let open = try await OpenTimeline()
    defer {
        open.player.stop()
        open.fixture.clean()
    }
    let player = open.player
    await player.load(items: open.items, context: open.fixture.context)
    let selection = try #require(player.evidence?.selection)
    let gone = try #require(open.items.first { $0.time == open.at(cleanup.goneStart) })
    player.seek(to: try #require(selection.offset(of: timelineSource(gone))) + 1.5)
    await player.settled()
    try #require(player.image != nil && open.pictures(from: cleanup.goneStart))
    if playing {
        player.consentToSound()
        player.play()
        try await waitUntil("the sound to play") { !open.sounds.sounding.isEmpty }
        open.pace.hold()
    }

    try cleanup.run(in: open.fixture)
    try await waitUntil("the removed part to go") {
        open.holds(cleanup.goneWord).isEmpty && !open.pictures(from: cleanup.goneStart)
    }

    #expect(open.sounds.sounding.isEmpty)
    #expect(player.canShow)
    #expect(open.holds(cleanup.keptWord).contains("line"))
    #expect(player.evidence?.unavailable.contains { $0.reason == .deleted } == true)
}

@MainActor @Test(.timeLimit(.minutes(10)))
func aReplayHeldInThePastLetsGoOfWhatACleanupRemoves() async throws {
    let open = try await OpenTimeline(seconds: 3_600)
    defer {
        open.player.stop()
        open.fixture.clean()
    }
    let player = open.player
    await player.load(items: [], context: open.fixture.context)
    let window = try #require(player.window)
    player.seek(to: open.at(1.5).timeIntervalSince(window.start))
    await player.settled()
    try #require(!player.isLive && open.pictures(from: 0))
    player.setReplayCovered(true)

    try Cleanup.range.run(in: open.fixture)
    try await waitUntil("the removed part to go") {
        open.holds("cedar").isEmpty && !open.pictures(from: 0)
    }

    #expect(open.holds("garden").contains("line"))
}

@MainActor @Test func nothingIsCopiedFromBehindAnOpenTimeline() async throws {
    let open = try await OpenTimeline()
    defer {
        open.player.stop()
        open.fixture.clean()
    }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let model = SearchPanelModel()
    model.access = { true }
    model.clipboard = { board }
    model.accept(SearchResponse(items: open.items, mode: .keyword), for: model.request)
    model.showTimeline(open.items, player: open.player)
    #expect(!model.copyText())
    #expect(board.string(forType: .string) == nil)
}

@MainActor @Test(.timeLimit(.minutes(10)), arguments: ["", "planning"])
func theResultListLetsGoOfWhatACleanupRemoves(query: String) async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0, text: "planning cedar page")
    try fixture.audio(5)
    try fixture.screen(600, text: "planning garden page")
    let model = SearchPanelModel()
    var state = MenuState()
    state.isDatabaseOpen = true
    model.update(state, search: fixture.search)
    model.request.query = query
    await model.refresh(model.request, using: fixture.search)
    try #require(model.items.count == 3)
    let kept = try #require(model.items.firstIndex { $0.snippet.contains("cedar") })
    model.move(kept)
    let watch = Task { await model.watchRows(using: fixture.search, every: .milliseconds(50)) }
    defer { watch.cancel() }

    _ = try fixture.context.database.deleteRecords(
        from: fixture.start.addingTimeInterval(590),
        to: fixture.start.addingTimeInterval(620)
    )
    try await waitUntil("the removed row to go") { model.items.count <= 2 }

    #expect(model.items.count == 2)
    #expect(!model.items.contains { $0.snippet.contains("garden") })
    #expect(model.items[model.selection].snippet.contains("cedar"))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func theResultListWaitsWhileATimelineOfMarkedRowsIsOpen() async throws {
    let open = try await OpenTimeline()
    defer { open.fixture.clean() }
    let search = open.fixture.panel.search
    let model = SearchPanelModel()
    var state = MenuState()
    state.isDatabaseOpen = true
    model.update(state, search: search)
    await model.refresh(model.request, using: search)
    let rows = model.items.count
    try #require(rows == 4)
    for index in 0..<rows { model.marks.toggle(at: index) }
    let handoff = model.marks.handoff(context: open.fixture.context, canAccess: { _ in true })
    let chosen = try #require(handoff)
    model.showTimeline(chosen.items, canAccess: chosen.canAccess, player: open.player)
    await open.player.load(
        items: chosen.items,
        context: open.fixture.context,
        canAccess: chosen.canAccess
    )

    try Cleanup.range.run(in: open.fixture)
    await model.dropGoneRows(using: search)
    await open.player.removeGone()
    #expect(model.items.count == rows)
    #expect(open.player.canShow)
    #expect(open.holds("cedar").isEmpty && open.holds("garden").contains("line"))

    model.closeTimeline()
    await model.dropGoneRows(using: search)
    #expect(model.items.count == 2)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aReusedSpeechNumberIsNotTakenForTheOldSpeech() async throws {
    let open = try await OpenTimeline()
    defer {
        open.player.stop()
        open.fixture.clean()
    }
    guard case .audio(let old) = open.items[3].source else {
        Issue.record("The last item is speech")
        return
    }
    await open.player.load(items: open.items, context: open.fixture.context)
    try Cleanup.recent.run(in: open.fixture)
    let tape = try open.fixture.recording(300, seconds: 10)
    let new = try open.fixture.speech(300.5, length: 9, segment: tape, text: "violet talk")
    guard case .audio(let record) = new.source else { return }
    try #require(record.id == old.id)

    await open.player.removeGone()
    #expect(open.holds("garden").isEmpty && open.holds("violet").isEmpty)
    #expect(open.holds("cedar").contains("line"))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func anOpenTimelineStaysExactlyAsItIsWhenNothingInItGoes() async throws {
    let open = try await OpenTimeline()
    defer {
        open.player.stop()
        open.fixture.clean()
    }
    let player = open.player
    let other = try open.fixture.moment(5_000, updated: 5_010, text: "elsewhere")
    await player.load(items: open.items, context: open.fixture.context)
    player.seek(to: 1.7)
    await player.settled()
    let image = try #require(player.image)
    let lines = player.evidence?.lines
    let changes = Changes()
    withObservationTracking {
        _ = (player.evidence, player.image, player.frame, player.offset, player.frameLoading)
    } onChange: {
        changes.note()
    }

    _ = try open.fixture.context.database.deleteRecords(
        from: other.time,
        to: other.time.addingTimeInterval(20)
    )
    for _ in 0..<5 { await player.removeGone() }

    #expect(changes.count == 0)
    #expect(player.image === image)
    #expect(player.offset == 1.7)
    #expect(player.evidence?.lines == lines)
}

@MainActor @Test(.timeLimit(.minutes(10)))
func playbackCarriesOnInPlaceWhenAnotherPartGoes() async throws {
    let open = try await OpenTimeline()
    defer {
        open.player.stop()
        open.fixture.clean()
    }
    let player = open.player
    await player.load(items: open.items, context: open.fixture.context)
    let garden = try timelineSource(open.items[2])
    player.seek(to: try #require(player.evidence?.selection.offset(of: garden)) + 1)
    player.consentToSound()
    player.play()
    try await waitUntil("the sound to play") { !open.sounds.sounding.isEmpty }
    open.pace.hold()
    let before = try #require(player.place?.time)

    try Cleanup.range.run(in: open.fixture)
    try await waitUntil("the removed part to go") { open.holds("cedar").isEmpty }

    #expect(player.playing)
    #expect(open.sounds.sounding == [0])
    #expect(!open.sounds.events.contains(.stop(0)))
    #expect(player.place?.stretch == 0)
    let after = try #require(player.place?.time)
    #expect(after >= before && after.timeIntervalSince(before) < 8)
}

@MainActor @Test(.timeLimit(.minutes(10)))
func theTimelineAroundOneMomentSaysOnceWhenItsNeighborsGo() async throws {
    let open = try await OpenTimeline()
    defer {
        open.player.stop()
        open.fixture.clean()
    }
    let player = open.player
    for offset in [12.0, 14, 16] {
        _ = try open.fixture.moment(offset, updated: offset + 1, text: "cedar extra")
    }
    let chosen = try open.fixture.moment(60, updated: 65, text: "garden chosen")
    player.around = chosen
    await player.load(items: [chosen], context: open.fixture.context)
    try #require(open.holds("cedar").count > 3)

    try Cleanup.range.run(in: open.fixture)
    try await waitUntil("the removed part to go") { open.holds("cedar").isEmpty }

    #expect(open.holds("garden").contains("line"))
    #expect(player.place?.time == chosen.time)
    let notes = player.evidence?.unavailable.map(\.track) ?? []
    #expect(Set(notes) == [.screen, .microphone] && notes.count == 2)
    #expect(player.neighborhood?.contains { $0.snippet.contains("cedar") } == false)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func aLocalOnlyPictureInAnOpenTimelineGoesWithItsRecording() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let tape = try fixture.recording(8, seconds: 6)
    let spoken = try fixture.speech(9, length: 4, segment: tape)
    try await LocalPlayRig.save(into: context, at: fixture.start.addingTimeInterval(8.75))
    let player = TimelinePlayerModel(
        gate: PreviewAudioGate(),
        cleanupDelay: .seconds(60),
        now: { fixture.start.addingTimeInterval(7_200) }
    )
    defer { player.stop() }
    await player.load(items: [spoken], context: context)
    await player.settled()
    try #require(player.localPicture != nil && player.image != nil)
    await player.removeGone()
    await player.settled()
    #expect(player.localPicture != nil && player.image != nil)

    _ = try RecentDeleter(
        database: context.database,
        mediaFolder: MediaFolder(dataDirectory: context.dataDirectory)
    ).delete(
        from: fixture.start.addingTimeInterval(8.5),
        to: fixture.start.addingTimeInterval(8.95)
    )
    await player.removeGone()
    await player.settled()

    #expect(player.canShow && player.evidence?.lines.count == 1)
    #expect(player.localPicture == nil && player.image == nil)
}

@MainActor @Test(.timeLimit(.minutes(10)), arguments: [nil, 3_600] as [TimeInterval?])
func anOpenPictureGoesWithItsVideoWhileItsPageStays(seconds: TimeInterval?) async throws {
    let open = try await OpenTimeline(seconds: seconds)
    defer {
        open.player.stop()
        open.fixture.clean()
    }
    let player = open.player
    await player.load(items: seconds == nil ? open.items : [], context: open.fixture.context)
    let window = player.window?.start ?? open.fixture.start
    player.seek(to: open.at(1.5).timeIntervalSince(window))
    await player.settled()
    try #require(player.image != nil && open.pictures(from: 0))
    player.setReplayCovered(true)

    _ = try RetentionJob(
        database: open.fixture.context.database,
        mediaFolder: MediaFolder(dataDirectory: open.fixture.context.dataDirectory),
        policy: RetentionPolicy(videoDays: 1, audioDays: 30, textDays: 30)
    ).run(now: open.fixture.start.addingTimeInterval(86_400 + 100))
    try await waitUntil("the removed picture to go") {
        player.image == nil && player.held == nil
            && player.evidence?.frames.joined().contains {
                $0.record.capturedAt < open.at(20)
            } == false
    }

    #expect(player.canShow)
    #expect(open.holds("cedar").contains("line"))
    let left = player.evidence?.frames.joined().map(\.record.capturedAt) ?? []
    #expect(!left.isEmpty && left.allSatisfy { $0 > open.at(20) })
}

@Test func landingKeepsThePlaceOrMovesToTheNextKeptPart() throws {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    func period(_ from: TimeInterval, _ to: TimeInterval) throws -> TimelinePeriod {
        let moment = Moment(
            timestamp: start.addingTimeInterval(from),
            appName: "Notes",
            bundleID: "test.notes",
            windowTitle: "",
            text: "",
            source: .accessibility,
            updatedAt: start.addingTimeInterval(to)
        )
        return try #require(
            TimelinePeriod(SearchItem(source: .screen(moment), snippet: "", score: 0, foundBy: []))
        )
    }
    let parts = [try period(0, 10), try period(100, 110), try period(200, 210)]
    let old = TimelineSelection(periods: parts)
    let left = TimelineSelection(periods: [parts[0], parts[2]])
    func check(
        _ kept: TimelineSelection,
        at offset: TimeInterval,
        _ to: TimeInterval,
        _ inside: Bool
    ) {
        let landing = kept.landing(from: old, at: offset)
        #expect(landing.offset == to && landing.inside == inside)
    }
    check(left, at: 4, 4, true)
    check(left, at: 25, 15, true)
    check(left, at: 14, 10, false)
    check(TimelineSelection(periods: [parts[0]]), at: 25, 10, false)
    check(TimelineSelection(periods: []), at: 25, 0, false)
}

private final class Changes: @unchecked Sendable {
    private let lock = NSLock()
    private var noted = 0

    var count: Int { lock.withLock { noted } }

    func note() { lock.withLock { noted += 1 } }
}
