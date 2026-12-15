import Foundation
import RecallKit
import Testing

@Test func timelineTextUpToTheLimitStaysTheSame() {
    let text = String(repeating: "word ", count: 400)

    #expect(text.count == TimelineText.limit)
    #expect(TimelineText.clip(text) == text)
    #expect(TimelineText.clip("Short page") == "Short page")
}

@Test func longTimelineTextKeepsTheTopAndTheLatestWholeLines() {
    let lines = (0..<300).map { "line \($0) " + String(repeating: "x", count: 30) }
    let clipped = TimelineText.clip(lines.joined(separator: "\n"))
    let parts = clipped.components(separatedBy: "\n")
    let known = Set(lines)

    #expect(parts.first == lines.first)
    #expect(parts.last == lines.last)
    #expect(parts.filter { $0 == "…" }.count == 1)
    #expect(parts.filter { $0 != "…" }.allSatisfy { known.contains($0) })
    #expect(clipped.count <= TimelineText.limit)
    #expect(clipped.count > TimelineText.limit - 100)
}

@Test func longTimelineTextWithoutLinesIsCutAtTheSetLengths() {
    let text = String(repeating: "h", count: 1_000) + String(repeating: "t", count: 2_000)
    let tailLength = TimelineText.limit - TimelineText.headLength - TimelineText.gap.count
    let head = String(repeating: "h", count: TimelineText.headLength)
    let tail = String(repeating: "t", count: tailLength)

    #expect(TimelineText.clip(text) == head + "\n…\n" + tail)
    #expect(TimelineText.clip(text).count == TimelineText.limit)
}

@Test func timelineTextIsNeverCutInsideACharacter() {
    let family = "👨‍👩‍👧"
    let clipped = TimelineText.clip(String(repeating: family, count: 3_000))

    #expect(clipped.count == TimelineText.limit)
    #expect(clipped.filter { $0 != Character(family) } == "\n…\n")
}
