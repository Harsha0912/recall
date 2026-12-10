import Testing

@testable import RecallScreen

private let reader = BrowserURLReader()

@Test func readsURLFromWindowDocument() {
    let window = FakeNode(role: "AXWindow", document: "https://swift.org/documentation/")
    #expect(reader.url(in: window) == "https://swift.org/documentation/")
}

@Test func readsURLFromWebArea() {
    let window = FakeNode(
        role: "AXWindow",
        children: [
            .group([FakeNode(role: "AXWebArea", url: "https://github.com/Harsha0912/recall")])
        ]
    )
    #expect(reader.url(in: window) == "https://github.com/Harsha0912/recall")
}

@Test func ignoresLocalFileDocumentAndKeepsLooking() {
    let window = FakeNode(
        role: "AXWindow",
        document: "file:///Users/me/notes.html",
        children: [FakeNode(role: "AXWebArea", url: "https://example.com/")]
    )
    #expect(reader.url(in: window) == "https://example.com/")
}

@Test func fallsBackToAddressBarAndAddsScheme() {
    let addressBar = FakeNode(
        role: "AXTextField",
        value: "github.com/Harsha0912/recall",
        label: "Address and search bar"
    )
    let window = FakeNode(role: "AXWindow", children: [.group([addressBar])])
    #expect(reader.url(in: window) == "https://github.com/Harsha0912/recall")
}

@Test func ignoresSearchWordsTypedInAddressBar() {
    let addressBar = FakeNode(
        role: "AXTextField",
        value: "best pizza near me",
        label: "Address and search bar"
    )
    #expect(reader.url(in: FakeNode(role: "AXWindow", children: [addressBar])) == nil)
}

/// Browser settings pages can show saved passwords, so only web addresses
/// count. Without an address, the capture pipeline drops the page.
@Test(arguments: [
    "chrome://password-manager/passwords",
    "edge://wallet/passwords",
    "about:logins",
    "about:",
    "file:///Users/me/notes.html",
])
func ignoresNonWebAddressInAddressBar(text: String) {
    let addressBar = FakeNode(role: "AXTextField", value: text, label: "Address and search bar")
    #expect(reader.url(in: FakeNode(role: "AXWindow", children: [addressBar])) == nil)
}

@Test(arguments: [
    ("http://example.com/", "http://example.com/"),
    ("localhost:8080/app", "https://localhost:8080/app"),
    ("web.archive.org/web/2/https://a.com/", "https://web.archive.org/web/2/https://a.com/"),
    ("example.com?t=1:2", "https://example.com?t=1:2"),
])
func keepsWebAddressInAddressBar(text: String, expected: String) {
    let addressBar = FakeNode(role: "AXTextField", value: text, label: "Address and search bar")
    #expect(reader.url(in: FakeNode(role: "AXWindow", children: [addressBar])) == expected)
}

@Test func returnsNilWhenNoAddressAnywhere() {
    let window = FakeNode(role: "AXWindow", children: [.text("New Tab")])
    #expect(reader.url(in: window) == nil)
}

@Test func knowsCommonBrowsers() {
    #expect(BrowserURLReader.isBrowser(bundleID: "com.apple.Safari"))
    #expect(BrowserURLReader.isBrowser(bundleID: "com.google.Chrome"))
    #expect(BrowserURLReader.isBrowser(bundleID: "org.mozilla.firefox"))
    #expect(!BrowserURLReader.isBrowser(bundleID: "com.tinyspeck.slackmacgap"))
}

@Test func knowsVivaldi() {
    #expect(BrowserURLReader.isBrowser(bundleID: "com.vivaldi.Vivaldi"))
}

@Test func knowsOpera() {
    #expect(BrowserURLReader.isBrowser(bundleID: "com.operasoftware.Opera"))
}

/// A window whose web area sits after `fillerCount` plain elements.
private func windowWithWebAreaAfter(_ fillerCount: Int) -> FakeNode {
    let filler = (0..<fillerCount).map { _ in FakeNode(role: "AXGroup") }
    let webArea = FakeNode(role: "AXWebArea", url: "https://example.com/")
    return FakeNode(role: "AXWindow", children: filler + [webArea])
}

@Test func stopsSearchingAfterMaxNodes() {
    var limited = BrowserURLReader()
    limited.maxNodes = 50
    #expect(limited.url(in: windowWithWebAreaAfter(10)) == "https://example.com/")
    #expect(limited.url(in: windowWithWebAreaAfter(100)) == nil)
}

@Test func stopsSearchingWhenTimeRunsOut() {
    var limited = BrowserURLReader()
    limited.maxDuration = .milliseconds(35)
    // Moves 10 ms per read: one read sets the deadline, then one per element,
    // so only the window and two children are visited.
    limited.now = SteppingClock().tick
    #expect(limited.url(in: windowWithWebAreaAfter(1)) == "https://example.com/")
    limited.now = SteppingClock().tick
    #expect(limited.url(in: windowWithWebAreaAfter(5)) == nil)
}

/// A clock that moves forward 10 milliseconds every time it is read.
private final class SteppingClock: @unchecked Sendable {
    private var current = ContinuousClock.now

    @Sendable func tick() -> ContinuousClock.Instant {
        current += .milliseconds(10)
        return current
    }
}

@Test func webAreaWinsOverAnAddressBarFoundEarlier() {
    let addressBar = FakeNode(
        role: "AXTextField",
        value: "typed.example",
        label: "Address and search bar"
    )
    let webArea = FakeNode(role: "AXWebArea", url: "https://real.example/")
    let window = FakeNode(role: "AXWindow", children: [addressBar, .group([webArea])])
    #expect(reader.url(in: window) == "https://real.example/")
}
