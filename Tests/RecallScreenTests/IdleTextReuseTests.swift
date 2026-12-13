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
