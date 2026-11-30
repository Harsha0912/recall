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
