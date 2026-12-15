import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallServer

private let card = "4111 1111 1111 1111"

private func screen(_ text: String, headAndTail: Bool = true) -> RecordEntry {
    RecordEntry(
        moment: Moment(
            timestamp: Date(timeIntervalSince1970: 1_000),
            appName: "Browser",
            bundleID: "com.example.browser",
            windowTitle: "Checkout",
            text: text,
            source: .accessibility
        ),
        headAndTail: headAndTail
    )
}

@Test func aCardNumberAcrossTheHeadCutIsMaskedBeforeTheCut() {
    let before = String(repeating: "a", count: 490)
    let entry = screen(before + " " + card + " " + String(repeating: "b", count: 4_000))

    #expect(!entry.text.contains("4111"))
    #expect(!entry.text.contains("1111"))
    #expect(entry.text.contains("\n…\n"))
    #expect(entry.truncated == true)
    #expect(entry.text.count <= RecordEntry.maxTextLength)
}

@Test func aCardNumberAcrossTheTailCutIsMaskedBeforeTheCut() {
    let before = String(repeating: "a", count: 3_000)
    let entry = screen(before + " " + card + " " + String(repeating: "b", count: 1_486))

    #expect(!entry.text.contains("1111"))
    #expect(entry.text.hasSuffix("bbbb"))
    #expect(entry.truncated == true)
    #expect(entry.text.count <= RecordEntry.maxTextLength)
}

@Test func shortScreenTextIsSentWhole() {
    let entry = screen("Order total\nThanks for your order")

    #expect(entry.text == "Order total\nThanks for your order")
    #expect(entry.truncated == nil)
}

@Test func theSearchPageStillGetsTheFirstCharactersUnmasked() {
    let text = card + " " + String(repeating: "b", count: 3_000)
    let entry = screen(text, headAndTail: false)

    #expect(entry.text == String(text.prefix(RecordEntry.maxTextLength)))
    #expect(entry.text.hasPrefix(card))
    #expect(entry.truncated == true)
}
