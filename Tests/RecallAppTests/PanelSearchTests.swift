import Foundation
@testable import RecallAudio
import RecallCore
import RecallKit
import RecallServer
import RecallStorage
import Testing

@testable import RecallApp

struct PanelSearchFixture {
    let context: CaptureContext
    let start = Date(timeIntervalSince1970: 1_700_000_000)

    init() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-panel-tests-\(UUID().uuidString)")
        context = CaptureContext(
            config: RecallConfig(dataDirectory: folder),
            hardware: .heavy,
            database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
            mediaFiles: LazyMediaFiles {
                try EncryptedFileStore(dataDirectory: folder, key: DatabaseKey.random())
            }
        )
    }

    var search: PanelSearch {
        PanelSearch(
            context: context,
            search: ServiceSearch(database: context.database, engine: nil)
        )
    }

    func clean() {
        try? FileManager.default.removeItem(at: context.dataDirectory)
    }

    func screen(
        _ offset: TimeInterval,
        app: String = "Browser",
        text: String = "Project planning agenda"
    ) throws {
        try context.database.moments.insert(
            Moment(
                timestamp: start.addingTimeInterval(offset),
                appName: app,
                bundleID: "test.\(app)",
                windowTitle: "Planning",
                text: text,
                source: .accessibility
            )
        )
    }

    func audio(_ offset: TimeInterval, speaker: String = "Speaker 1") throws {
        try context.database.transcripts.insert(
            TranscriptRecord(
                stream: .system,
                startedAt: start.addingTimeInterval(offset),
                endedAt: start.addingTimeInterval(offset + 5),
                speaker: speaker,
                text: "Project planning discussion"
            )
        )
    }
}

@Test func panelRecentResultsMixSourcesAndGroupRepeatedScreens() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0)
    try fixture.screen(10)
    try fixture.audio(20)

    let answer = try await fixture.search.results(RecallKit.SearchRequest(query: " \n "))

    #expect(answer.items.count == 2)
    #expect(
        answer.items.map(\.time) == [
            fixture.start.addingTimeInterval(20), fixture.start.addingTimeInterval(10),
        ]
    )
    #expect(answer.items.last?.similar == 1)
    #expect(answer.items.last?.snippet == "Project planning agenda")
}

@Test func panelRecentAppAndDateFiltersApplyBeforeCandidateLimit() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0, app: "Editor")
    try fixture.screen(10, app: "Editor", text: "A different document")
    for offset in 20..<40 {
        try fixture.screen(Double(offset))
    }
    let answer = try await fixture.search.results(
        RecallKit.SearchRequest(
            query: "",
            app: "editor",
            since: fixture.start,
            until: fixture.start.addingTimeInterval(10),
            limit: 1
        )
    )

    #expect(answer.items.count == 1)
    #expect(answer.items.first?.time == fixture.start)
    guard case .screen(let moment) = answer.items.first?.source else {
        Issue.record("Expected an app-filtered screen result")
        return
    }
    #expect(moment.appName == "Editor")
}

@Test func panelRecentSpeakerAndKindFiltersMatchRecordedAudio() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(30)
    try fixture.audio(0)
    try fixture.audio(10, speaker: "Speaker 2")
    try fixture.audio(20)

    let answer = try await fixture.search.results(
        RecallKit.SearchRequest(
            query: "",
            kind: .audio,
            speaker: "speaker 1",
            since: fixture.start.addingTimeInterval(5),
            until: fixture.start.addingTimeInterval(25)
        )
    )

    #expect(answer.items.count == 1)
    #expect(answer.items.first?.time == fixture.start.addingTimeInterval(20))
}

@Test func panelKeywordSearchUsesLocalServiceAndSafeAvailabilityMessage() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0)
    let search = PanelSearch(
        context: fixture.context,
        search: ServiceSearch(
            database: fixture.context.database,
            engine: nil,
            unavailableReason: { "private engine detail" }
        )
    )

    let answer = try await search.results(RecallKit.SearchRequest(query: "agenda"))

    #expect(answer.items.count == 1)
    #expect(answer.mode == .keyword)
    #expect(answer.note == "Showing keyword matches. Meaning search is unavailable.")
    do {
        _ = try await search.results(RecallKit.SearchRequest(query: "agenda", mode: .meaning))
        Issue.record("Expected meaning search availability error")
    } catch let error as PanelSearchError {
        #expect(error.localizedDescription.contains("private engine detail") == false)
        #expect(error.localizedDescription.contains("keyword search"))
    }
}

@Test func panelFilterChoicesComeFromStoredNames() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0, app: "Editor")
    try fixture.screen(10)
    try fixture.audio(0)
    try fixture.audio(10, speaker: "Speaker 2")

    let filters = try await fixture.search.filters()

    #expect(filters.apps == ["Browser", "Editor"])
    #expect(filters.speakers == ["Speaker 2", "Speaker 1"])
}

@Test func panelSearchPropagatesCancellation() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await fixture.search.results(RecallKit.SearchRequest(query: ""))
    }

    do {
        _ = try await task.value
        Issue.record("Expected cancelled search")
    } catch is CancellationError {
    }
}

@Test func panelCompletesTheLastTypedWordWithoutChangingRegularSearch() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(1)
    try fixture.audio(5)
    let request = RecallKit.SearchRequest(query: "Project plan", mode: .keyword)
    let partial = try await fixture.search.results(request)
    #expect(partial.items.count == 2)
    let ordinary = try await SearchService(database: fixture.context.database, engine: nil).search(
        request
    )
    #expect(ordinary.items.isEmpty)
    let complete = try await fixture.search.results(.init(query: "Project plan ", mode: .keyword))
    #expect(complete.items.isEmpty)
}

@Test func panelGroupsLongRepeatedSpeechOnlyWithinOneSourceAndSpeaker() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for offset in 0..<4 {
        let start = fixture.start.addingTimeInterval(Double(offset * 10))
        try fixture.context.database.transcripts.insert(
            TranscriptRecord(
                stream: offset == 3 ? .mic : .system,
                startedAt: start,
                endedAt: start.addingTimeInterval(3),
                speaker: offset == 2 ? "Second" : "First",
                text: "Review our meeting agenda today"
            )
        )
    }
    let recent = try await fixture.search.results(.init(query: ""))
    #expect(recent.items.map(\.similar) == [0, 0, 1])
    let matches = try await fixture.search.results(.init(query: "meeting age", mode: .keyword))
    #expect(matches.items.count == 3)
    #expect(matches.items.map(\.similar).reduce(0, +) == 1)
}

@MainActor @Test func panelRestoresAudioOnlyOnRequestAndReloadsWithoutPlaying() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let file = "media/audio/recording.m4a.enc"
    let segment = try context.database.audioSegments.insert(
        AudioSegment(
            stream: .mic,
            file: file,
            startedAt: fixture.start,
            endedAt: fixture.start.addingTimeInterval(2),
            bytes: 100
        )
    )
    try context.database.transcripts.insert(
        TranscriptRecord(
            audioSegmentID: try #require(segment.id),
            stream: .mic,
            startedAt: fixture.start,
            endedAt: fixture.start.addingTimeInterval(1),
            text: "Meeting"
        )
    )
    let results = try await fixture.search.results(.init(query: ""))
    let item = try #require(results.items.first)
    let model = MomentDetailModel()
    await model.load(item: item, context: context) { _, _ in nil }
    #expect(model.restoreState == nil)

    var attempts = 0
    await model.load(item: item, context: context) { missing, current in
        guard missing == file else { return nil }
        return {
            attempts += 1
            if attempts == 1 { throw CocoaError(.fileWriteOutOfSpace) }
            let url = current.dataDirectory.appendingPathComponent("silence.m4a")
            try AACFileWriter.write(Array(repeating: 0, count: 32_000), to: url)
            try current.mediaFiles.store().write(Data(contentsOf: url), at: file)
        }
    }
    #expect(attempts == 0)
    #expect(model.audioRange == nil)
    let first = try #require(model.restore(item: item, context: context))
    #expect(model.restore(item: item, context: context) == nil)
    await first.value
    #expect(attempts == 1)
    guard case .failed = model.restoreState else {
        Issue.record("Expected a retry after the failed restore")
        return
    }
    let retry = try #require(model.restore(item: item, context: context))
    await retry.value
    #expect(attempts == 2)
    #expect(model.restoreState == nil)
    #expect(model.audioRange == 0...1)
    #expect(!model.playing)
    #expect(model.audioMessage == nil)
}

@MainActor @Test func panelScrubbingCancelsThePreviousFrameRestore() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0)
    let context = fixture.context
    let results = try await fixture.search.results(.init(query: ""))
    let item = try #require(results.items.first)
    guard case .screen(let moment) = item.source else {
        Issue.record("Expected a screen result")
        return
    }
    let row = try #require(try context.database.moments.rowID(for: moment.id))
    for offset in 0...1 {
        let start = fixture.start.addingTimeInterval(Double(offset))
        let segment = try context.database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: "media/video/\(offset).mp4.enc",
                startedAt: start,
                endedAt: start.addingTimeInterval(1),
                bytes: 100,
                width: 320,
                height: 192
            )
        )
        try context.database.video.insertFrame(
            FrameRecord(
                capturedAt: start,
                displayID: 1,
                videoSegmentID: try #require(segment.id),
                offsetMilliseconds: 0,
                momentRowID: row
            )
        )
    }
    let model = MomentDetailModel()
    await model.load(item: item, context: context) { file, _ in
        guard file == "media/video/0.mp4.enc" else { return nil }
        return { Issue.record("Restore started after the selection changed") }
    }
    let restore = try #require(model.restore(item: item, context: context))
    model.frameIndex = 1
    await restore.value
    await model.loadFrame(context: context)
    #expect(model.frame?.capturedAt == fixture.start.addingTimeInterval(1))
    #expect(model.restoreState == nil)
}

@MainActor @Test func panelKeepsTypedQueryWhenDatabaseOpens() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(Date().timeIntervalSince(fixture.start))
    let panel = SearchPanelController()
    var state = MenuState()
    let draft = try #require(panel.prepare(search: nil, state: state))
    draft.request.query = "planning"
    draft.period = .week
    draft.open()
    panel.update(state, away: false, search: fixture.search)
    #expect(draft.search == nil)
    state.isDatabaseOpen = true
    panel.update(state, away: false, search: fixture.search)
    let ready = try #require(panel.model)
    #expect(ready.request.query == "planning")
    #expect(ready.period == .week)
    let search = try #require(ready.search)
    await ready.refresh(ready.request, using: search)
    let item = try #require(ready.detail)
    guard case .screen(let moment) = item.source else {
        Issue.record("Expected a matching screen result")
        return
    }
    #expect(moment.text == "Project planning agenda")
}

@MainActor @Test func panelDoesNotRestorePendingSearchAfterLockOrSleep() throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let interruptions = [(true, false, false), (false, true, false), (false, false, true)]
    for (away, locked, asleep) in interruptions {
        let panel = SearchPanelController()
        var state = MenuState()
        let draft = try #require(panel.prepare(search: nil, state: state))
        draft.request.query = "planning"
        state.isDatabaseOpen = true
        state.isAway = locked
        state.isAsleep = asleep
        panel.update(state, away: away, search: fixture.search)
        #expect(draft.search == nil)
        #expect(panel.model == nil)
        state.isAway = false
        state.isAsleep = false
        panel.update(state, away: false, search: fixture.search)
        #expect(panel.model == nil)
        let reopened = try #require(panel.prepare(search: fixture.search, state: state))
        #expect(reopened.request.query.isEmpty)
        #expect(reopened.search != nil)
    }
}

@MainActor @Test func panelStaysSearchableWhilePausedAndClearsOnDatabaseClose() throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let panel = SearchPanelController()
    var state = MenuState()
    state.control.paused = true
    state.isDatabaseOpen = true
    let model = try #require(panel.prepare(search: fixture.search, state: state))
    #expect(model.paused)
    model.request.query = "planning"
    let reopened = try #require(panel.prepare(search: fixture.search, state: state))
    #expect(reopened.request.query == "planning")
    #expect(reopened.focus == 1)
    state.isDatabaseOpen = false
    panel.update(state, away: false, search: nil)
    #expect(panel.model == nil)
}

@MainActor @Test func panelDistinguishesStartupFromFailureAndRecoversOnRetry() throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let panel = SearchPanelController()
    var state = MenuState()
    let draft = try #require(panel.prepare(search: nil, state: state))
    draft.request.query = "planning"
    #expect(!draft.openFailed)
    state.openFailure = "Could not open database"
    panel.update(state, away: false, search: fixture.search)
    #expect(draft.openFailed)
    #expect(draft.search == nil)
    panel.dismiss()
    let reopened = try #require(panel.prepare(search: fixture.search, state: state))
    #expect(reopened.openFailed)
    #expect(reopened.search == nil)
    reopened.request.query = "agenda"
    state.openFailure = nil
    panel.update(state, away: false, search: nil)
    #expect(!reopened.openFailed)
    #expect(reopened.search == nil)
    state.isDatabaseOpen = true
    panel.update(state, away: false, search: fixture.search)
    #expect(reopened.search != nil)
    #expect(reopened.request.query == "agenda")
}

@MainActor @Test func panelStopsLookingForAScreenPreviewWhenTheMomentIsGone() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0)
    let results = try await fixture.search.results(.init(query: ""))
    let item = try #require(results.items.first)
    let model = MomentDetailModel()
    var checks = 0
    await model.load(
        item: item,
        context: fixture.context,
        now: fixture.start,
        wait: { _ in
            checks += 1
            #expect(model.canShowDetails)
            try fixture.context.database.moments.deleteMoments(since: fixture.start)
            try fixture.screen(0, app: "Replacement")
        }
    )
    #expect(checks == 1)
    #expect(model.message != nil)
    #expect(!model.canShowDetails)
    #expect(model.snapshot == nil)
    #expect(model.image == nil)
    #expect(!model.waitingForFrames)
}

@MainActor @Test func panelOldPreviewCannotReopenDetailsAfterAContextChange() async throws {
    let original = try PanelSearchFixture()
    defer { original.clean() }
    let replacement = try PanelSearchFixture()
    defer { replacement.clean() }
    try original.screen(0)
    let results = try await original.search.results(.init(query: ""))
    let item = try #require(results.items.first)
    let model = MomentDetailModel()
    var checks = 0
    await model.load(
        item: item,
        context: original.context,
        now: original.start,
        wait: { _ in
            checks += 1
            try #require(checks == 1)
            #expect(model.canShowDetails)
            await model.load(item: item, context: replacement.context)
            #expect(!model.canShowDetails)
        }
    )
    #expect(checks == 1)
    #expect(model.message != nil)
    #expect(!model.canShowDetails)
    #expect(model.snapshot == nil)
    #expect(model.image == nil)
}

private enum PreviewInterruption: CaseIterable {
    case cancel, dismiss, revoke
}

@MainActor @Test(arguments: PreviewInterruption.allCases)
private func panelCancelsPendingPreview(_ interruption: PreviewInterruption) async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0)
    let results = try await fixture.search.results(.init(query: ""))
    let item = try #require(results.items.first)
    let model = MomentDetailModel()
    var checks = 0
    let task = Task {
        var allowed = true
        await model.load(
            item: item,
            context: fixture.context,
            canAccess: { allowed },
            now: fixture.start,
            wait: { _ in
                checks += 1
                switch interruption {
                case .cancel: withUnsafeCurrentTask { $0?.cancel() }
                case .dismiss: model.stop()
                case .revoke: allowed = false
                }
            }
        )
    }
    await task.value
    #expect(checks == 1)
    #expect(model.snapshot == nil)
    #expect(model.image == nil)
    #expect(model.message == nil)
    #expect(!model.waitingForFrames)
}

@MainActor @Test func panelPreviewFallsBackForMissingOrDisabledRecordings() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0)
    let results = try await fixture.search.results(.init(query: ""))
    let item = try #require(results.items.first)
    let model = MomentDetailModel()
    var waited = Duration.zero
    await model.load(
        item: item,
        context: fixture.context,
        now: fixture.start,
        wait: { waited += $0 }
    )
    #expect(waited > .zero && waited <= .seconds(330))
    #expect(model.previewMessage != nil)
    #expect(!model.waitingForFrames)
    #expect(model.snapshot != nil)

    var context = fixture.context
    for enabled in [true, false] {
        context.config.visualRecord.enabled = enabled
        await model.load(
            item: item,
            context: context,
            now: enabled ? fixture.start.addingTimeInterval(600) : fixture.start,
            wait: { _ in Issue.record("Unexpected wait for a recording") }
        )
        #expect(model.previewMessage != nil)
        #expect(model.image == nil)
    }
}
