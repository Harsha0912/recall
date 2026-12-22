import CoreGraphics
import Foundation
import Testing

@testable import RecallScreen

private final class FakeInputClock {
    var time = Date(timeIntervalSince1970: 1_000_000)
    var lastInput = Date(timeIntervalSince1970: 0)

    var secondsSinceInput: TimeInterval { time.timeIntervalSince(lastInput) }
}

private final class CountingWalker {
    var walks = 0
    var text = "Inbox"
    var stoppedEarly = false

    func walk() -> TextWalker.Walk {
        walks += 1
        return (text, stoppedEarly)
    }
}

private func window(_ title: String = "Inbox", x: Double = 0) -> IdleTextReuse.Window {
    IdleTextReuse.Window(
        bundleID: "com.apple.mail",
        title: title,
        place: WindowPlace(
            processID: 42,
            frame: CGRect(x: x, y: 0, width: 800, height: 600),
            title: title
        ),
        url: nil
    )
}

private func makeReuse(_ clock: FakeInputClock) -> IdleTextReuse {
    IdleTextReuse(secondsSinceInput: { clock.secondsSinceInput }, now: { clock.time })
}

@Test func anUntouchedMacWithTheSameWindowWalksEveryTenSeconds() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    for _ in 0..<60 {
        #expect(reuse.text(in: window(), walk: walker.walk) == "Inbox")
        clock.time += 5
    }
    #expect(walker.walks == 30)
}

@Test func inputSinceTheLastWalkWalksAgain() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    _ = reuse.text(in: window(), walk: walker.walk)
    clock.lastInput = clock.time + 5
    walker.text = "Inbox\nNew message"
    clock.time += 40
    #expect(reuse.text(in: window(), walk: walker.walk) == "Inbox\nNew message")
    clock.time += 5
    #expect(reuse.text(in: window(), walk: walker.walk) == "Inbox\nNew message")
    #expect(walker.walks == 2)
}

@Test func recentInputAlwaysWalks() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    for _ in 0..<5 {
        clock.lastInput = clock.time - 5
        _ = reuse.text(in: window(), walk: walker.walk)
        clock.time += 2
    }
    #expect(walker.walks == 5)
}

@Test func aDifferentWindowWalksEvenWithoutInput() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    _ = reuse.text(in: window(), walk: walker.walk)
    clock.time += 5
    _ = reuse.text(in: window("Sent"), walk: walker.walk)
    clock.time += 5
    _ = reuse.text(in: window("Sent", x: 100), walk: walker.walk)
    #expect(walker.walks == 3)
}

@Test func forgettingTheLastReadWalksAgain() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    _ = reuse.text(in: window(), walk: walker.walk)
    reuse.forget()
    clock.time += 5
    _ = reuse.text(in: window(), walk: walker.walk)
    #expect(walker.walks == 2)
}

@Test func anUnknownWindowPlaceWalksEveryTime() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    var unplaced = window()
    unplaced.place = nil
    for _ in 0..<3 {
        _ = reuse.text(in: unplaced, walk: walker.walk)
        clock.time += 5
    }
    #expect(walker.walks == 3)
}

@Test func emptyTextIsNotReused() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    walker.text = ""
    _ = reuse.text(in: window(), walk: walker.walk)
    walker.text = "Inbox"
    clock.time += 5
    #expect(reuse.text(in: window(), walk: walker.walk) == "Inbox")
    #expect(walker.walks == 2)
}

@Test func aWalkThatStoppedEarlyIsNotReused() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    walker.stoppedEarly = true
    _ = reuse.text(in: window(), walk: walker.walk)
    clock.time += 5
    _ = reuse.text(in: window(), walk: walker.walk)
    #expect(walker.walks == 2)
}

@Test func aClockGoingBackwardsWalksAgain() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    _ = reuse.text(in: window(), walk: walker.walk)
    clock.time -= 10
    _ = reuse.text(in: window(), walk: walker.walk)
    #expect(walker.walks == 2)
}

@Test func idleBrowserRetriesWhenDocumentTextAppears() throws {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let url = "https://garden.example/board/overview"
    let body = FakeNode.text("Orchard inventory available after loading")
    func tree(_ children: [FakeNode]) -> FakeNode {
        let address = FakeNode(role: "AXTextField", value: url, label: "Address and search bar")
        return FakeNode(
            role: "AXWindow",
            document: url,
            children: [
                FakeNode(role: "AXToolbar", children: [address]),
                FakeNode(role: "AXWebArea", url: url, children: children),
            ]
        )
    }
    var key = window("Board")
    key.bundleID = "com.google.Chrome"
    let loading = tree([])
    let loaded = tree([body])
    let reader = BrowserURLReader()
    key.url = reader.url(in: loading)
    try #require(key.url == url && reader.url(in: loaded) == url)
    let instant = ContinuousClock.now
    let walker = TextWalker(limits: .standard, now: { instant })
    let source = AccessibilityReader(walker: walker, textReuse: reuse)
    func read(_ node: FakeNode) -> String {
        let page = ScreenSnapshot(
            appName: "Browser",
            bundleID: key.bundleID,
            windowTitle: key.title,
            text: "",
            capturedAt: clock.time,
            isBrowser: true,
            window: key.place
        )
        return source.readContent(in: node, snapshot: page).text
    }
    let first = read(loading)
    #expect(!first.contains("Orchard"))
    clock.time += 10
    let second = read(loaded)
    #expect(body.valueWasRead)
    #expect(body.roleReads == 1)
    #expect(second.contains("Orchard inventory"))
    for _ in 1...3 {
        clock.time += 3
        #expect(read(loaded) == second)
    }
    #expect(body.roleReads == 1)
    clock.time += 1
    let fresh = read(loaded)
    #expect(body.roleReads == 2)
    #expect(fresh.contains("Orchard inventory"))
}

private enum AddressFallback: CaseIterable {
    case sameURL, hitLimit, failedURL
}

@Test(arguments: AddressFallback.allCases)
private func uncertainAddressInvalidatesIdleBrowserTextEvenWhenTheURLMatches(
    fallback: AddressFallback
) {
    let clock = FakeInputClock()
    let instant = ContinuousClock.now
    var reader = AccessibilityReader(
        walker: TextWalker(limits: .standard, now: { instant }),
        textReuse: makeReuse(clock)
    )
    reader.urlReader.now = { instant }
    if fallback == .hitLimit { reader.urlReader.maxNodes = 1 }
    let url = "https://garden.example/board"
    func read(_ body: FakeNode, documentFails: Bool = false) -> ScreenSnapshot {
        let area = FakeNode(
            role: "AXWebArea",
            url: url,
            children: [body],
            urlFails: documentFails && fallback == .failedURL
        )
        let root = FakeNode(
            role: "AXWindow",
            document: url,
            children: [area],
            documentFails: documentFails
        )
        let page = ScreenSnapshot(
            appName: "Browser",
            bundleID: "com.google.Chrome",
            windowTitle: "Board",
            text: "",
            capturedAt: clock.time,
            isBrowser: true,
            window: window("Board").place
        )
        let snapshot = reader.readContent(in: root, snapshot: page)
        if !documentFails || fallback == .sameURL { #expect(snapshot.url == url) }
        return snapshot
    }

    #expect(read(.text("Original board")).text == "Original board")
    clock.time += 4
    let loading = FakeNode.text("Loading board")
    let uncertain = read(loading, documentFails: true)
    if fallback != .sameURL {
        #expect(uncertain.url == nil)
        #expect(uncertain.pixelText == .blocked)
        #expect(uncertain.text.isEmpty)
        #expect(!loading.valueWasRead)
    } else {
        #expect(uncertain.text == "Loading board")
    }
    clock.time += 2
    let loaded = FakeNode.text("Updated board")
    #expect(read(loaded).text == "Updated board")
    clock.time += 2
    #expect(read(loaded).text == "Updated board")
    #expect(loaded.roleReads == 1)
}

@Test func idleBrowserDoesNotReuseConflictingWebAreas() {
    let clock = FakeInputClock()
    var reader = AccessibilityReader(textReuse: makeReuse(clock))
    let counts = BrowserReadCounts()
    reader.verification = counts
    let url = "https://garden.example/board"
    let page = ScreenSnapshot(
        appName: "Browser",
        bundleID: "com.google.Chrome",
        windowTitle: "Board",
        text: "",
        capturedAt: clock.time,
        isBrowser: true,
        window: window("Board").place
    )
    let forbidden = FakeNode.text("Private account")
    let conflict = FakeNode(role: "AXWebArea", url: "https://bank.example", children: [forbidden])
    let first = FakeNode(role: "AXWebArea", url: url, children: [.text("Original board")])
    let mixed = FakeNode(role: "AXWindow", document: url, children: [first, conflict])
    #expect(reader.readContent(in: mixed, snapshot: page).text == "Original board")
    #expect(first.childrenReads == 1)
    #expect(conflict.nodeReads == 1)
    #expect(conflict.childrenReads == 0)
    #expect(counts.summary.contains("multipleAreas=1"))
    #expect(!forbidden.valueWasRead)
    clock.time += 5
    let next = FakeNode(role: "AXWebArea", url: url, children: [.text("New board")])
    let clean = FakeNode(role: "AXWindow", document: url, children: [next])
    #expect(reader.readContent(in: clean, snapshot: page).text == "New board")
}

@Test func browserVerificationCountsWalkReasonsWithoutContent() {
    let clock = FakeInputClock()
    let counts = BrowserReadCounts()
    let instant = ContinuousClock.now
    var reader = AccessibilityReader(
        walker: TextWalker(limits: .standard, now: { instant }),
        textReuse: makeReuse(clock)
    )
    #expect(reader.verification == nil)
    reader.verification = counts
    let url = "https://garden.example/board"
    let page = ScreenSnapshot(
        appName: "Browser",
        bundleID: "com.google.Chrome",
        windowTitle: "Board",
        text: "",
        capturedAt: clock.time,
        isBrowser: true,
        window: window("Board").place
    )
    func read(_ children: [FakeNode]) -> ScreenSnapshot {
        let root = FakeNode(role: "AXWindow", document: url, children: children)
        return reader.readContent(in: root, snapshot: page)
    }
    let empty = FakeNode(role: "AXWebArea", url: url)
    #expect(read([]).pixelText == .blocked)
    #expect(read([empty]).pixelText == .emptyDocument)
    let field = FakeNode(role: "AXSecureTextField", value: "Synthetic hidden value")
    #expect(read([empty, field, field]).pixelText == .blocked)
    #expect(!field.valueWasRead)
    let failed = FakeNode(role: "AXWebArea", url: url, childrenFail: true)
    #expect(read([failed]).pixelText == .blocked)
    let body = FakeNode.text("Synthetic page contents")
    let loaded = FakeNode(role: "AXWebArea", url: url, children: [body])
    #expect(read([loaded]).text == "Synthetic page contents")
    clock.time += 5
    #expect(read([loaded]).text == "Synthetic page contents")
    #expect(body.roleReads == 1)
    #expect(
        counts.summary
            == "Verification browser walk=5 cached=1 interfaceOnly=1 empty=1 document=1 staticText=1 eligible=1 protectedOrFailedRole=1 childrenFailed=1"
    )
}

@Test func browserVerificationSeparatesUnreachableDocumentReasons() {
    let counts = BrowserReadCounts()
    let instant = ContinuousClock.now
    var walker = TextWalker(limits: .standard, now: { instant })
    let address = "https://garden.example/board"
    let body = FakeNode.text("Synthetic body")
    let areas = [
        FakeNode(role: "AXWebArea", children: [body], urlFails: true),
        FakeNode(role: "AXWebArea", children: [body]),
        FakeNode(role: "AXWebArea", url: "https://other.example/", children: [body]),
    ]
    for area in areas {
        let result = walker.browserText(
            from: FakeNode(role: "AXWindow", children: [area]),
            address: address,
            verification: counts
        )
        #expect(result.walk.text.isEmpty)
        #expect(!result.canReadEmptyDocument)
    }
    walker.limits.maxNodes = 1
    let limited = walker.browserText(
        from: FakeNode(role: "AXWindow", children: areas),
        address: address,
        verification: counts
    )
    #expect(limited.walk.stoppedEarly)
    #expect(!body.valueWasRead)
    #expect(
        counts.summary
            == "Verification browser walk=4 interfaceOnly=1 limit=1 areaReadFailed=1 areaMissingAddress=1 areaConflict=1"
    )
}

@Test func idleReuseLastsUnderTenSeconds() {
    #expect(IdleTextReuse.longestReuse == 10)
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    _ = reuse.text(in: window(), walk: walker.walk)
    clock.time += 9
    _ = reuse.text(in: window(), walk: walker.walk)
    #expect(walker.walks == 1)
    clock.time += 1
    _ = reuse.text(in: window(), walk: walker.walk)
    #expect(walker.walks == 2)
    clock.time += 25
    _ = reuse.text(in: window(), walk: walker.walk)
    #expect(walker.walks == 3)
}

@Test func aStablePageIsReusedWithinTheWindow() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    var page = window("Board")
    page.url = "https://garden.example/board"
    for _ in 0..<10 {
        #expect(reuse.text(in: page, walk: walker.walk) == "Inbox")
        clock.time += 1
    }
    #expect(walker.walks == 1)
}

@Test func aSameAddressEditIsSeenAfterTenIdleSeconds() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    var page = window("Board")
    page.url = "https://garden.example/board"
    walker.text = "Draft one"
    #expect(reuse.text(in: page, walk: walker.walk) == "Draft one")
    clock.time += 4
    walker.text = "Draft one\nEdited line"
    clock.time += 5
    #expect(reuse.text(in: page, walk: walker.walk) == "Draft one")
    clock.time += 1
    #expect(reuse.text(in: page, walk: walker.walk) == "Draft one\nEdited line")
    #expect(walker.walks == 2)
}

@Test func aWalkCutByTheCharacterLimitIsNotReused() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let limits = TextWalkLimits(
        maxDepth: 50,
        maxNodes: 1000,
        maxCharacters: 8,
        maxDuration: .seconds(60)
    )
    let tree = FakeNode.group([.text("abcde"), .text("fghij"), .text("klmno")])
    var walks = 0
    let walk: () -> TextWalker.Walk = {
        walks += 1
        return TextWalker(limits: limits).walkText(from: tree)
    }
    #expect(reuse.text(in: window(), walk: walk) == "abcde")
    clock.time += 5
    #expect(reuse.text(in: window(), walk: walk) == "abcde")
    #expect(walks == 2)
}

@Test func aWalkCutByTheDepthLimitIsNotReused() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let limits = TextWalkLimits(
        maxDepth: 2,
        maxNodes: 1000,
        maxCharacters: 10_000,
        maxDuration: .seconds(60)
    )
    let tree = FakeNode.group([
        .text("level 1"),
        .group([.text("level 2"), .group([.text("level 3")])]),
    ])
    var walks = 0
    let walk: () -> TextWalker.Walk = {
        walks += 1
        return TextWalker(limits: limits).walkText(from: tree)
    }
    #expect(reuse.text(in: window(), walk: walk) == "level 1\nlevel 2")
    clock.time += 5
    #expect(reuse.text(in: window(), walk: walk) == "level 1\nlevel 2")
    #expect(walks == 2)
}
