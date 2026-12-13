import RecallCore
import RecallKit
import Testing

private actor DetailedSource: CaptureSource {
    nonisolated let name = "Audio"
    func start() async throws {}
    func stop() async {}
    func apply(_ state: RecordingState) async {}
    func statusLine() async -> String { "system recording (silenced: a window)" }
    func statusDetails() async -> [String] { ["Google Chrome: 1 window in doubt (on screen)"] }
}

private actor StatusOnlySource: StatusSource {
    nonisolated let name = "Transcription"
    func statusLine() async -> String { "3 chunks transcribed" }
}

@Test func aSourcesDetailsComeIndentedUnderItsLine() async {
    let live = LiveSources(sources: [DetailedSource()])

    #expect(
        await live.statusLines() == [
            "Audio: system recording (silenced: a window)",
            "  Google Chrome: 1 window in doubt (on screen)",
        ]
    )
}

@Test func aStatusOnlySourceKeepsItsPlaceInTheLinesButIsNeverStarted() async {
    let live = LiveSources(sources: [DetailedSource(), StatusOnlySource(), DetailedSource()])

    #expect(live.sources.count == 2)
    #expect(
        await live.statusLines() == [
            "Audio: system recording (silenced: a window)",
            "  Google Chrome: 1 window in doubt (on screen)",
            "Transcription: 3 chunks transcribed",
            "Audio: system recording (silenced: a window)",
            "  Google Chrome: 1 window in doubt (on screen)",
        ]
    )
}
