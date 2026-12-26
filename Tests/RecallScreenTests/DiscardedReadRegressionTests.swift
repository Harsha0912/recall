import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private struct DiscardCase: Sendable {
    let titles: [AttributeRead]
    let discards: Int
    let kept: String?
}

private let cases = [
    DiscardCase(
        titles: [.value("One"), .value("Two"), .value("Two"), .value("Two")],
        discards: 1,
        kept: "Two"
    ),
    DiscardCase(titles: [.value("One"), .failed, .failed], discards: 2, kept: nil),
    DiscardCase(titles: [.failed], discards: 1, kept: nil),
    DiscardCase(titles: [.value("One"), .value("One")], discards: 0, kept: "One"),
]

@Test(arguments: cases.indices)
func aReadThatIsThrownAwayIsForgottenToo(index: Int) {
    var answers = cases[index].titles
    var discards = 0
    let result = AccessibilityReader.readWithSteadyTitle(
        title: { answers.isEmpty ? .failed : answers.removeFirst() },
        discard: { discards += 1 },
        read: { title in
            ScreenSnapshot(
                appName: "Browser",
                bundleID: "com.example.browser",
                windowTitle: title,
                text: "text of \(title)",
                capturedAt: Date(timeIntervalSince1970: 1_800_000_000)
            )
        }
    )
    #expect(discards == cases[index].discards)
    #expect(result?.windowTitle == cases[index].kept)
}
