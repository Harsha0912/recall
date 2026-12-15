import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private let search = "claude help - Google Search"
private let help = "Resetting your password | Claude Help Center"
private let support = "https://support.claude.com/en/articles/reset"

private func page(title: String) -> ScreenSnapshot {
    ScreenSnapshot(
        appName: "Browser",
        bundleID: "com.google.Chrome",
        windowTitle: title,
        text: "",
        capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
        isBrowser: true,
        window: WindowPlace(
            processID: 42,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            title: title
        )
    )
}

private func source() -> AccessibilityReader {
    AccessibilityReader(
        exclusions: ExclusionList(
            bundleIDs: [],
            hosts: [],
            privateWindowMarkers: ["Private Browsing"]
        ),
        textReuse: IdleTextReuse(secondsSinceInput: { 0 })
    )
}

private func supportWindow() -> FakeNode {
    let body = FakeNode.text("How to reset your password")
    let area = FakeNode(role: "AXWebArea", url: support, children: [body])
    return FakeNode(role: "AXWindow", children: [.group([area])])
}

private func read(titles: [AttributeRead]) -> (ScreenSnapshot?, [String]) {
    let reader = source()
    let window = supportWindow()
    var answers = titles
    var reads: [String] = []
    let result = AccessibilityReader.readWithSteadyTitle(
        title: { answers.isEmpty ? .failed : answers.removeFirst() },
        read: { title in
            reads.append(title)
            return reader.readContent(in: window, snapshot: page(title: title))
        }
    )
    return (result, reads)
}

@Test func aTitleThatChangesDuringTheReadIsReadAgainWithTheNewPage() {
    let (result, reads) = read(titles: [.value(search), .value(help), .value(help), .value(help)])
    #expect(reads == [search, help])
    #expect(result?.windowTitle == help)
    #expect(result?.window?.title == help)
    #expect(result?.url == support)
    #expect(result?.text.contains("How to reset your password") == true)
}

@Test func aTitleThatKeepsChangingSavesNothing() {
    let (result, reads) = read(
        titles: [.value(search), .value(help), .value(help), .value("Other")]
    )
    #expect(reads == [search, help])
    #expect(result == nil)
}

@Test func aTitleThatCannotBeReadAgainSavesNothing() {
    let (result, reads) = read(titles: [.value(search), .failed, .failed])
    #expect(reads == [search])
    #expect(result == nil)
}

@Test func aSteadyTitleIsReadOnce() {
    let (result, reads) = read(titles: [.value(help), .value(help)])
    #expect(reads == [help])
    #expect(result?.windowTitle == help)
    #expect(result?.url == support)
}

@Test func aTitleThatTurnsPrivateDuringTheReadKeepsThePageOut() {
    let secret = "Reset — Private Browsing"
    let (result, reads) = read(
        titles: [.value(search), .value(secret), .value(secret), .value(secret)]
    )
    #expect(reads == [search, secret])
    #expect(result?.windowTitle == secret)
    #expect(result?.url == nil)
    #expect(result?.text.isEmpty == true)
}
