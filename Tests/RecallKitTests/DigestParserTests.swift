import Foundation
import Testing

@testable import RecallKit

@Test func aGoodAnswerBecomesSections() throws {
    let sections = try DigestParser.sections(from: goodDigestAnswer, day: "2026-12-11")

    #expect(sections.day == "2026-12-11")
    #expect(sections.summary == "Planned the garden fair and fixed the ticket page.")
    #expect(sections.projects == [.init(name: "Garden fair", notes: ["Wrote the volunteer list"])])
    #expect(sections.conversations == ["Talked with Sam about the stall plan"])
    #expect(sections.openLoops == ["Send the map to the printer"])
}

@Test func anAnswerAfterAThinkingBlockOrInAFenceIsRead() throws {
    let wrapped = "<think>\nlet me see\n</think>\n```json\n\(goodDigestAnswer)\n```"

    let sections = try DigestParser.sections(from: wrapped, day: "2026-12-11")

    #expect(sections.projects.map(\.name) == ["Garden fair"])
}

@Test func aPartialAnswerKeepsWhatItHas() throws {
    let partial = #"{"summary": "A quiet day of reading.", "projects": "not a list"}"#

    let sections = try DigestParser.sections(from: partial, day: "2026-12-11")

    #expect(sections.summary == "A quiet day of reading.")
    #expect(sections.projects.isEmpty)
    #expect(sections.conversations.isEmpty)
    #expect(sections.openLoops.isEmpty)
}

@Test(arguments: [
    ("", "it was empty"),
    ("I could not write a summary today.", "it was not JSON"),
    (#"{"summary": "Planned the fair", "projects": [{"name": "#, "cut off or broken"),
    (#"["summary"]"#, "it was not JSON"),
    (#"{"summary": "", "projects": []}"#, "no summary and no projects"),
    (#"{"summary": 12}"#, "no summary and no projects"),
])
func junkAnswersFailClearly(answer: String, reason: String) {
    #expect {
        try DigestParser.sections(from: answer, day: "2026-12-11")
    } throws: { error in
        guard case .unreadableAnswer(let why) = error as? DigestFailure else { return false }
        return why.contains(reason) && "\(error)".contains("No file was written")
    }
}

@Test func linesAreFlattenedCappedAndCannotStartHeadings() throws {
    let long = String(repeating: "a", count: 2_000)
    let answer = """
        {"summary": "Line one\\nLine two", "projects": [{"name": "## Fake heading", \
        "notes": ["\(long)"]}], "conversations": ["x", "x", "x", "x", "x", "x", "x", "x"]}
        """

    let sections = try DigestParser.sections(from: answer, day: "2026-12-11")

    #expect(sections.summary == "Line one Line two")
    #expect(sections.projects.first?.name == "Fake heading")
    #expect(sections.projects.first?.notes.first?.count == DigestParser.itemLimit)
    #expect(sections.conversations.count == DigestParser.listLimit)
}

@Test func aThinkTagInsideAValueDoesNotCutTheAnswer() throws {
    let answer =
        #"{"summary": "Read a page titled </think> {\"x\": 1}", "projects": "#
        + #"[{"name": "Notes", "notes": []}]}"#

    let sections = try DigestParser.sections(from: answer, day: "2026-12-11")

    #expect(sections.summary.hasPrefix("Read a page titled </think>"))
    #expect(sections.projects.map(\.name) == ["Notes"])
}
