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

@Test func anUntouchedMacWithTheSameWindowWalksOncePerMinute() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    for _ in 0..<60 {
        #expect(reuse.text(in: window(), walk: walker.walk) == "Inbox")
        clock.time += 10
    }
    #expect(walker.walks == 10)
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
    clock.time += 10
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
    clock.time += 10
    _ = reuse.text(in: window("Sent"), walk: walker.walk)
    clock.time += 10
    _ = reuse.text(in: window("Sent", x: 100), walk: walker.walk)
    #expect(walker.walks == 3)
}

@Test func forgettingTheLastReadWalksAgain() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    _ = reuse.text(in: window(), walk: walker.walk)
    reuse.forget()
    clock.time += 10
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
        clock.time += 10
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
    clock.time += 10
    #expect(reuse.text(in: window(), walk: walker.walk) == "Inbox")
    #expect(walker.walks == 2)
}

@Test func aWalkThatStoppedEarlyIsNotReused() {
    let clock = FakeInputClock()
    let reuse = makeReuse(clock)
    let walker = CountingWalker()
    walker.stoppedEarly = true
    _ = reuse.text(in: window(), walk: walker.walk)
    clock.time += 10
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
    for _ in 1...5 {
        clock.time += 10
        #expect(read(loaded) == second)
    }
    #expect(body.roleReads == 1)
    clock.time += 10
    let fresh = read(loaded)
    #expect(body.roleReads == 2)
    #expect(fresh.contains("Orchard inventory"))
}

@Test func idleBrowserDoesNotReuseConflictingWebAreas() {
    let clock = FakeInputClock()
    let reader = AccessibilityReader(textReuse: makeReuse(clock))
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
    #expect(!forbidden.valueWasRead)
    clock.time += 10
    let next = FakeNode(role: "AXWebArea", url: url, children: [.text("New board")])
    let clean = FakeNode(role: "AXWindow", document: url, children: [next])
    #expect(reader.readContent(in: clean, snapshot: page).text == "New board")
}
