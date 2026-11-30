import CoreGraphics
import Testing

@testable import RecallScreen

/// An Accessibility window the test describes.
private struct FakeAXWindow: WindowAddressSource {
    var frame: CGRect?
    var url: String?
    func address() -> String? { url }
}

private let window = ScreenWindow(
    windowID: 7,
    processID: 12,
    title: "Docs",
    frame: CGRect(x: 100, y: 50, width: 800, height: 600)
)

@Test func theAccessibilityWindowAtTheSamePlaceGivesTheAddress() {
    let found = BrowserWindowAddresses.address(
        of: window,
        among: [
            FakeAXWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300), url: "https://a.com"),
            FakeAXWindow(
                frame: CGRect(x: 100.5, y: 50, width: 800, height: 600),
                url: "https://b.com"
            ),
        ]
    )
    #expect(found == "https://b.com")
}

@Test func noMatchOrDisagreeingMatchesGiveNoAddress() {
    #expect(BrowserWindowAddresses.address(of: window, among: [FakeAXWindow]()) == nil)
    #expect(
        BrowserWindowAddresses.address(
            of: window,
            among: [FakeAXWindow(frame: nil, url: "https://a.com")]
        ) == nil
    )
    let samePlace = window.frame
    #expect(
        BrowserWindowAddresses.address(
            of: window,
            among: [
                FakeAXWindow(frame: samePlace, url: "https://a.com"),
                FakeAXWindow(frame: samePlace, url: "https://chase.com"),
            ]
        ) == nil
    )
    #expect(
        BrowserWindowAddresses.address(
            of: window,
            among: [FakeAXWindow(frame: samePlace, url: nil)]
        ) == nil
    )
}

private struct FakeMinimizableWindow: WindowAddressSource {
    var frame: CGRect?
    var isMinimized: Bool
    var url: String?
    func address() -> String? { url }
}

@Test func aMinimizedWindowIsReadAndAWindowAccessibilityDoesNotListIsNot() {
    let minimized = ScreenWindow(
        windowID: 8,
        processID: 12,
        title: "Mail",
        frame: window.frame,
        isOnScreen: false
    )
    let reads = BrowserWindowAddresses.reads(
        windows: [window, minimized],
        inTime: { true },
        candidates: { _ in
            [
                FakeMinimizableWindow(
                    frame: window.frame,
                    isMinimized: false,
                    url: "https://a.com"
                ),
                FakeMinimizableWindow(frame: window.frame, isMinimized: true, url: "https://b.com"),
            ]
        }
    )
    #expect(reads.addresses == [7: "https://a.com", 8: "https://b.com"])
    #expect(reads.unreadable.isEmpty)

    let otherSpace = BrowserWindowAddresses.reads(
        windows: [minimized],
        inTime: { true },
        candidates: { _ in
            [FakeMinimizableWindow(frame: window.frame, isMinimized: false, url: "https://a.com")]
        }
    )
    #expect(otherSpace == BrowserWindowReads())
}

@Test func aMatchedWindowWithNoAddressAndAWindowPastTheBudgetAreUnreadable() {
    let second = ScreenWindow(
        windowID: 9,
        processID: 12,
        title: "Mail",
        frame: CGRect(x: 0, y: 0, width: 500, height: 500)
    )
    var checks = 0
    let reads = BrowserWindowAddresses.reads(
        windows: [window, second],
        inTime: {
            checks += 1
            return checks == 1
        },
        candidates: { _ in [FakeAXWindow(frame: window.frame, url: nil)] }
    )
    #expect(reads.addresses.isEmpty)
    #expect(reads.unreadable == [7, 9])
}
