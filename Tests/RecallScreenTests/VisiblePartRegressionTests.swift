import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private let address = "https://garden.example/thread"

private func rows(_ range: Range<Int>) -> [String] {
    range.map { "row \($0) of what the program printed" }
}

private func walker() -> TextWalker {
    let instant = ContinuousClock.now
    return TextWalker(limits: .standard, now: { instant })
}

private func area(_ text: String, showing part: NSRange?) -> FakeNode {
    let node = FakeNode(role: "AXTextArea", value: text)
    node.shownRange = part
    return node
}

private final class StepClock {
    private var time = ContinuousClock.now

    func next() -> ContinuousClock.Instant {
        time += .milliseconds(1)
        return time
    }
}

private final class GrowingText: AccessibilityNode {
    private let before: String
    private let after: String
    private var reads = 0

    init(before: String, after: String) {
        self.before = before
        self.after = after
    }

    var role: String? { "AXTextArea" }
    var subrole: String? { nil }
    var title: String? { nil }
    var label: String? { nil }
    var url: String? { nil }
    var document: String? { nil }
    var placeholder: String? { nil }
    var urlRead: AttributeRead { .missing }
    var documentRead: AttributeRead { .missing }
    var childrenRead: [GrowingText]? { [] }

    var value: String? {
        reads += 1
        return reads == 1 ? before : after
    }

    func shownCharacters() -> NSRange? {
        NSRange(location: after.utf16.count - 2_000, length: 2_000)
    }
}

@Test func aListWhoseVisibleRowsAreNotItsOwnIsReadFromTheTop() {
    let table = FakeNode(role: "AXTable", children: rows(0..<5_000).map(FakeNode.text))
    table.shownRows = [.text("somewhere else")]
    #expect(walker().collectText(from: table).hasPrefix("row 0 of"))
}

@Test func aLongListThatRunsOutOfTimeStillSavesWhatIsOnScreen() {
    let clock = StepClock()
    var limits = TextWalkLimits.standard
    limits.maxDuration = .milliseconds(100)
    let nodes = rows(0..<1_000).map(FakeNode.text)
    let table = FakeNode(role: "AXTable", children: nodes)
    table.shownRows = Array(nodes[980...])
    let text = TextWalker(limits: limits, now: { clock.next() }).collectText(from: table)
    #expect(text == rows(980..<1_000).joined(separator: "\n"))
}

@Test func outputThatOutgrewTheFirstReadIsReadAgain() {
    let node = GrowingText(
        before: rows(0..<5_000).joined(separator: "\n"),
        after: rows(0..<5_200).joined(separator: "\n")
    )
    let text = walker().collectText(from: node)
    #expect(text.hasSuffix("row 5199 of what the program printed"))
    #expect(!text.hasPrefix("row 0 of"))
}

@Test func oneVeryLongRowKeepsThePartOnScreen() {
    let text = (0..<30_000).map { "word\($0)" }.joined(separator: " ")
    let place = (text as NSString).range(of: "word15000 ").location
    let shown = NSRange(location: place, length: 2_000)
    let kept = walker().collectText(from: FakeNode.group([area(text, showing: shown)]))
    #expect(kept.contains("word15000 "))
    #expect(!kept.contains("word29999"))
}

@Test func theSameLongTextTwiceLeavesRoomForTheRest() {
    let text = rows(0..<850).joined(separator: "\n")
    let end = NSRange(location: text.utf16.count - 2_000, length: 2_000)
    let window = FakeNode.group([
        area(text, showing: nil), area(text, showing: end), .text("Last line"),
    ])
    #expect(walker().collectText(from: window) == text + "\nLast line")
}

@Test func aLongPageThatShowsOnlyAPictureIsReadFromTheTop() {
    let picture = FakeNode(role: "AXImage")
    let texts = rows(0..<5_000).map(FakeNode.text)
    let web = FakeNode(role: "AXWebArea", url: address, children: texts + [picture])
    web.pageTexts = [picture]
    let window = FakeNode(role: "AXWindow", children: [web])
    let read = walker().browserText(from: window, address: address)
    #expect(read.walk.text.hasPrefix("row 0 of"))
}

private func readsBelow(_ node: FakeNode) -> Int {
    node.allChildren.reduce(0) { $0 + $1.nodeReads + readsBelow($1) }
}

@Test func hiddenRowsShareOneLimitForTheWholeWindow() {
    var nodes: [FakeNode] = []
    var shown: [FakeNode] = []
    for number in 0..<120 {
        nodes.append(.group((0..<40).map { _ in FakeNode(role: "AXButton") }))
        let text = FakeNode.text("shown \(number)")
        nodes.append(text)
        shown.append(text)
    }
    let table = FakeNode(role: "AXTable", children: nodes)
    table.shownRows = shown
    _ = walker().collectText(from: table)
    #expect(readsBelow(table) < 7_000)
}

@Test(arguments: [false, true])
func aSilentPartOfAPageTakesTheNumberGroupsAroundItAlong(isArea: Bool) {
    let silent =
        isArea
        ? FakeNode(role: "AXWebArea", url: address, urlFails: true)
        : FakeNode(role: "AXTextField", value: "x")
    let window = FakeNode(
        role: "AXWindow",
        children: [
            .text("Paid"), .text("4111"), .text("5222"), silent, .text("7447"), .text("Total"),
        ]
    )
    let text = walker().browserText(from: window, address: address).walk.text
    #expect(text.hasPrefix("Paid") && text.hasSuffix("Total"))
    #expect(["4111", "5222", "7447"].filter(text.contains).count < 2, "\(text)")
}
