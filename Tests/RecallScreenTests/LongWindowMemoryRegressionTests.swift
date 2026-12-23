import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private func makeReader() -> AccessibilityReader {
    let instant = ContinuousClock.now
    return AccessibilityReader(
        walker: TextWalker(limits: .standard, now: { instant }),
        textReuse: IdleTextReuse(secondsSinceInput: { 0 })
    )
}

private func chat(_ title: String) -> ScreenSnapshot {
    ScreenSnapshot(
        appName: "Chat",
        bundleID: "com.example.chat",
        windowTitle: title,
        text: "",
        capturedAt: Date(timeIntervalSince1970: 1_800_000_000),
        isBrowser: false,
        window: WindowPlace(
            processID: 1,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            title: title
        )
    )
}

private func messages(showing part: Range<Int>) -> FakeNode {
    let nodes = (0..<5_000).map { number in
        FakeNode(role: "AXRow", children: [.text("row \(number) of the conversation")])
    }
    let table = FakeNode(role: "AXTable", children: nodes)
    table.shownRows = Array(nodes[part])
    return .group([table])
}

@Test func aDeleteAlsoForgetsWhatALongWindowShowed() {
    let reader = makeReader()
    let answering = messages(showing: 4_960..<5_000)
    let silent = messages(showing: 0..<0)

    let shown = reader.readContent(in: answering, snapshot: chat("Garden"))
    #expect(shown.text.hasPrefix("row 4960 of"))
    #expect(shown.isNewestPart)
    let repeated = reader.readContent(in: silent, snapshot: chat("Garden"))
    #expect(repeated.text == shown.text)

    reader.forgetLastRead()
    let after = reader.readContent(in: silent, snapshot: chat("Garden"))
    #expect(after.text.hasPrefix("row 0 of"))
    #expect(!after.text.contains("row 4960 of"))
    #expect(!after.isNewestPart)
}

@Test func oneLongWindowNeverGetsTheTextOfAnother() {
    let reader = makeReader()
    let first = reader.readContent(
        in: messages(showing: 4_960..<5_000),
        snapshot: chat("Garden")
    )
    #expect(first.text.hasPrefix("row 4960 of"))

    let second = reader.readContent(in: messages(showing: 0..<0), snapshot: chat("Work"))
    #expect(second.text.hasPrefix("row 0 of"))
    #expect(!second.text.contains("row 4960 of"))
}
