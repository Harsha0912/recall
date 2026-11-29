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
