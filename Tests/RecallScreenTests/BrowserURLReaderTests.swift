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

@Test(arguments: [
    "net.imput.helium",
    "ai.perplexity.comet",
    "org.chromium.Thorium",
    "ru.yandex.desktop.yandex-browser",
])
func knowsMoreChromiumBrowsers(bundleID: String) {
    #expect(BrowserURLReader.isBrowser(bundleID: bundleID))
}

@Test(arguments: [
    "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
    "com.microsoft.edgemac.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
    "com.brave.Browser.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
    "com.google.Chrome.beta.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
    "org.chromium.Chromium.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
    "com.apple.Safari.WebApp.5A6B7C8D-0000-0000-0000-000000000000",
])
func knowsWebAppsMadeByBrowsers(bundleID: String) {
    #expect(BrowserURLReader.isBrowser(bundleID: bundleID))
}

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
    limited.now = SteppingClock().tick
    #expect(limited.url(in: windowWithWebAreaAfter(1)) == "https://example.com/")
    limited.now = SteppingClock().tick
    #expect(limited.url(in: windowWithWebAreaAfter(5)) == nil)
}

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

@Test func readsEachRoleOnceWhileWalkingInterfaceThenContent() {
    let field = FakeNode(role: "AXTextField", value: "example.com/path")
    let toolbar = FakeNode(role: "AXToolbar", children: [field])
    let text = FakeNode.text("Welcome")
    let webArea = FakeNode(role: "AXWebArea", url: "chrome://newtab/", children: [text])
    let window = FakeNode(role: "AXWindow", children: [toolbar, webArea])

    #expect(reader.url(in: window) == "https://example.com/path")
    #expect([window, toolbar, field, webArea, text].map(\.roleReads) == [1, 1, 1, 1, 1])
    #expect([window, toolbar, field, webArea, text].map(\.childrenReads) == [0, 0, 0, 0, 0])
}

@Test func ignoresAddressBarWhenThePageAddressReadFails() {
    let addressBar = FakeNode(
        role: "AXTextField",
        value: "github.com",
        label: "Address and search bar"
    )
    let page = FakeNode(role: "AXWebArea", urlFails: true)
    let window = FakeNode(role: "AXWindow", children: [addressBar, page])
    #expect(reader.url(in: window) == nil)
}

@Test func ignoresAddressBarWhenTheWindowDocumentReadFails() {
    let addressBar = FakeNode(
        role: "AXTextField",
        value: "github.com",
        label: "Address and search bar"
    )
    let window = FakeNode(role: "AXWindow", children: [addressBar], documentFails: true)
    #expect(reader.url(in: window) == nil)
}

@Test func usesThePageAddressEvenWhenTheDocumentReadFails() {
    let page = FakeNode(role: "AXWebArea", url: "https://swift.org/")
    let window = FakeNode(role: "AXWindow", children: [page], documentFails: true)
    #expect(reader.url(in: window) == "https://swift.org/")
}

@Test func usesAddressBarWhenThePageHasNoAddress() {
    let addressBar = FakeNode(
        role: "AXTextField",
        value: "github.com",
        label: "Address and search bar"
    )
    let page = FakeNode(role: "AXWebArea")
    let window = FakeNode(role: "AXWindow", children: [addressBar, page])
    #expect(reader.url(in: window) == "https://github.com")
}

@Test func ignoresAddressBarWhenTheWalkStopsEarly() {
    var limited = BrowserURLReader()
    limited.maxNodes = 3
    let addressBar = FakeNode(
        role: "AXTextField",
        value: "github.com",
        label: "Address and search bar"
    )
    let filler = (0..<5).map { _ in FakeNode(role: "AXGroup") }
    let window = FakeNode(role: "AXWindow", children: [addressBar] + filler)
    #expect(limited.url(in: window) == nil)
}

@Test func ignoresAddressBarWhenANodeIsSkipped() {
    let skipped = FakeNode(role: "AXSecureTextField")
    let addressBar = FakeNode(
        role: "AXTextField",
        value: "github.com",
        label: "Address and search bar"
    )
    let window = FakeNode(role: "AXWindow", children: [addressBar, skipped])
    #expect(reader.url(in: window) == nil)
}

@Test func doesNotUseAFrameAddressWhenThePageAddressReadFails() {
    let frame = FakeNode(role: "AXWebArea", url: "https://ads.example/")
    let page = FakeNode(role: "AXWebArea", children: [frame], urlFails: true)
    #expect(reader.url(in: FakeNode(role: "AXWindow", children: [page])) == nil)
}

@Test func ignoresAddressBarWhenAChildrenReadFails() {
    let addressBar = FakeNode(
        role: "AXTextField",
        value: "github.com",
        label: "Address and search bar"
    )
    let page = FakeNode(role: "AXWebArea", url: "https://bank.example/")
    let content = FakeNode(role: "AXGroup", children: [page], childrenFail: true)
    let window = FakeNode(role: "AXWindow", children: [addressBar, content])
    #expect(reader.url(in: window) == nil)
}

@Test func doesNotUseAFrameAddressWhenThePageRoleStopsAnswering() {
    let frame = FakeNode(role: "AXWebArea", url: "https://ads.example/")
    let page = FakeNode(
        role: "AXWebArea",
        url: "https://bank.example/",
        children: [frame],
        roleAnswersOnce: true
    )
    let address = reader.url(in: FakeNode(role: "AXWindow", children: [page]))
    #expect(address != "https://ads.example/")
    #expect(address == "https://bank.example/")
}

@Test func doesNotUseAFrameAddressWhenThePageRoleCannotBeRead() {
    let frame = FakeNode(role: "AXWebArea", url: "https://ads.example/")
    let page = FakeNode(role: nil, url: "https://bank.example/", children: [frame])
    #expect(reader.url(in: FakeNode(role: "AXWindow", children: [page])) == nil)
}

@Test func ignoresAddressBarWhenANodeRoleCannotBeRead() {
    let addressBar = FakeNode(
        role: "AXTextField",
        value: "github.com",
        label: "Address and search bar"
    )
    let window = FakeNode(role: "AXWindow", children: [addressBar, FakeNode(role: nil)])
    #expect(reader.url(in: window) == nil)
}

@Test(arguments: [
    "/tmp/example.html", "//tmp/example.html", "~/example.html", "./example.html",
    "../example.html", "?page=example", "#section", "https:///example.html", "http://",
])
func aLocalPathOrMissingHostCannotBecomeAWebAddress(text: String) {
    let bar = FakeNode(role: "AXTextField", value: text, label: "Address and search bar")
    let walk = reader.walk(in: FakeNode(role: "AXWindow", children: [bar]))
    #expect(walk.page == .unread)
}

@Test func fileEvidencePreventsAnAddressBarFromGrantingWebAccess() {
    let file = "file:///tmp/example.html"
    let stale = FakeNode(role: "AXTextField", value: "example.org", label: "Address and search bar")
    for node in [
        FakeNode(role: "AXWindow", document: file, children: [stale]),
        FakeNode(role: "AXWindow", children: [stale, FakeNode(role: "AXWebArea", url: file)]),
    ] {
        let walk = reader.walk(in: node)
        #expect(walk.page == .unread)
        #expect(walk.sawFileURL)
    }
}

@Test func embeddedWebContentCannotReclassifyALocalFile() {
    let child = FakeNode(role: "AXWebArea", url: "https://example.com/")
    let parent = FakeNode(role: "AXWebArea", url: "file:///tmp/notes.html", children: [child])
    let walk = reader.walk(in: FakeNode(role: "AXWindow", children: [parent]))
    #expect(walk.page == .unread)
    #expect(walk.sawFileURL)
}
