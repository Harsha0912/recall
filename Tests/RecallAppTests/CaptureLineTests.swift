import Testing

@testable import RecallApp

@Test func captureLinesKeepEachSourceAndDropTheDetails() {
    let lines = CaptureLine.lines([
        "Screen text: recording, 3 moments",
        "  OCR: off while the visual record is off or paused",
        "Audio: mic recording, 2 clips saved",
        "Screen paused",
    ])
    #expect(
        lines == [
            CaptureLine(source: "Screen text", status: "recording, 3 moments"),
            CaptureLine(source: "Audio", status: "mic recording, 2 clips saved"),
        ]
    )
}
