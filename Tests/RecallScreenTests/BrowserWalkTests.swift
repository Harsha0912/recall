import Testing

@testable import RecallScreen

private func toolbar(_ fields: [FakeNode]) -> FakeNode {
    FakeNode(role: "AXToolbar", children: [.group(fields)])
}

private func field(_ value: String?, label: String? = nil) -> FakeNode {
    FakeNode(role: "AXTextField", value: value, label: label)
}

private func heavyPage() -> FakeNode {
    FakeNode(role: "AXWebArea", children: (0..<100).map { _ in .text("row") })
}

@Test func aHeavyPageThatCutsTheWalkShortLeavesTheAddressBarUnused() {
    var reader = BrowserURLReader()
    reader.maxNodes = 20
    let window = FakeNode(
        role: "AXWindow",
        children: [
            heavyPage(), toolbar([field("docs.example.com", label: "Address and search bar")]),
        ]
    )

    let walk = reader.walk(in: window)

    #expect(walk.page == .unread)
    #expect(walk.foundAddressField)
    #expect(!walk.readAddressField)
    #expect(walk.hitLimit)
}

@Test func aBlockedFrameBeyondTheLimitIsNotSavedUnderTheTypedAddress() {
    var reader = BrowserURLReader()
    reader.maxNodes = 20
    let frame = FakeNode(role: "AXWebArea", url: "https://blocked.example/")
    let page = FakeNode(
        role: "AXWebArea",
        children: (0..<50).map { _ in .group([]) } + [frame]
    )
    let window = FakeNode(
        role: "AXWindow",
        children: [page, toolbar([field("news.example", label: "Address and search bar")])]
    )

    #expect(reader.walk(in: window).page == .unread)

    reader.maxNodes = 2000
    #expect(reader.walk(in: window).page == .address("https://blocked.example/"))
}

@Test func aTranslatedAddressFieldIsFoundAsTheOnlyFieldInTheToolbar() {
    let window = FakeNode(
        role: "AXWindow",
        children: [toolbar([field("docs.example.com", label: "Adress- und Suchleiste")])]
    )

    #expect(BrowserURLReader().page(in: window) == .address("https://docs.example.com"))
}

@Test func anUnlabelledFieldIsNotTheAddressWhenItIsAmbiguousOrNotAHost() {
    let twoFields = FakeNode(
        role: "AXWindow",
        children: [toolbar([field("docs.example.com"), field("bank.example.com")])]
    )
    let notAHost = FakeNode(role: "AXWindow", children: [toolbar([field("cats")])])
    let outsideToolbar = FakeNode(role: "AXWindow", children: [field("docs.example.com")])
    let insidePage = FakeNode(
        role: "AXWindow",
        children: [
            FakeNode(
                role: "AXWebArea",
                children: [toolbar([field("docs.example.com", label: "Address and search bar")])]
            )
        ]
    )

    for window in [twoFields, notAHost, outsideToolbar, insidePage] {
        #expect(BrowserURLReader().page(in: window) == .unread)
    }
}

@Test func aWindowWhosePagesAreAllInternalNeedsNoAddressBar() {
    let devTools = FakeNode(
        role: "AXWindow",
        children: [
            FakeNode(role: "AXWebArea", url: "devtools://devtools/bundled/devtools_app.html")
        ]
    )
    let picker = FakeNode(
        role: "AXWindow",
        children: [FakeNode(role: "AXWebArea", url: "chrome://profile-picker/")]
    )

    #expect(BrowserURLReader().page(in: devTools) == .internalPage)
    #expect(BrowserURLReader().page(in: picker) == .internalPage)
}

@Test func aWindowWithNoAddressBarStaysUnreadUnlessEveryPageIsKnownInternal() {
    var short = BrowserURLReader()
    short.maxNodes = 2
    let noPage = FakeNode(role: "AXWindow", children: [.text("Picture in Picture")])
    let unnamedPage = FakeNode(role: "AXWindow", children: [FakeNode(role: "AXWebArea")])
    let source = FakeNode(
        role: "AXWindow",
        children: [FakeNode(role: "AXWebArea", url: "view-source:https://bank.example.com/")]
    )
    let longInternal = FakeNode(
        role: "AXWindow",
        children: [.text("a"), .text("b"), FakeNode(role: "AXWebArea", url: "chrome://settings/")]
    )

    for window in [noPage, unnamedPage, source] {
        #expect(BrowserURLReader().page(in: window) == .unread)
    }
    #expect(short.page(in: longInternal) == .unread)
}

@Test func theWalkSaysWhetherItFoundAndReadTheAddressField() {
    let unreadable = FakeNode(
        role: "AXWindow",
        children: [field(nil, label: "Address and search bar")]
    )
    let missing = FakeNode(role: "AXWindow", children: [.text("App")])

    #expect(
        BrowserURLReader().walk(in: unreadable)
            == PageWalk(page: .unread, foundAddressField: true, readAddressField: false)
    )
    #expect(BrowserURLReader().walk(in: missing) == PageWalk(page: .unread))
}
