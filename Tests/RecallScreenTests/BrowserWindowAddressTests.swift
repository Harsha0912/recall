import CoreGraphics
import Testing

@testable import RecallScreen

private struct FakeAXWindow: WindowAddressSource {
    var frame: CGRect?
    var url: String?
    var title: String? = "Docs"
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

@Test func anOffScreenWindowIsReadAndAWindowAccessibilityDoesNotListIsNot() {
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
                FakeTitledWindow(frame: window.frame, title: "Docs", url: "https://a.com"),
                FakeTitledWindow(frame: window.frame, title: "Mail", url: "https://b.com"),
            ]
        }
    )
    #expect(reads.addresses == [7: "https://a.com", 8: "https://b.com"])
    #expect(reads.unreadable.isEmpty)

    let otherSpace = BrowserWindowAddresses.reads(
        windows: [minimized],
        inTime: { true },
        candidates: { _ in
            [FakeTitledWindow(frame: window.frame, title: "Docs", url: "https://a.com")]
        }
    )
    #expect(otherSpace.addresses.isEmpty && otherSpace.unreadable.isEmpty)
    #expect(otherSpace.facts[8]?.walk == nil)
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

private struct FakeTitledWindow: WindowAddressSource {
    var frame: CGRect?
    var title: String?
    var url: String?
    func address() -> String? { url }
}

@Test func twoWindowsAtTheSamePlaceAreToldApartByTitle() {
    let mail = ScreenWindow(windowID: 8, processID: 12, title: "Mail", frame: window.frame)
    let reads = BrowserWindowAddresses.reads(
        windows: [window, mail],
        inTime: { true },
        candidates: { _ in
            [
                FakeTitledWindow(frame: window.frame, title: "Mail", url: "https://mail.com"),
                FakeTitledWindow(frame: window.frame, title: "Docs", url: "https://docs.com"),
            ]
        }
    )
    #expect(reads.addresses == [7: "https://docs.com", 8: "https://mail.com"])
    #expect(reads.unreadable.isEmpty)
}

@Test func aListedWindowOnAnotherSpaceIsReadByPlaceAndTitle() {
    let otherSpace = ScreenWindow(
        windowID: 8,
        processID: 12,
        title: "Mail",
        frame: window.frame,
        isOnScreen: false
    )
    let reads = BrowserWindowAddresses.reads(
        windows: [window, otherSpace],
        inTime: { true },
        candidates: { _ in
            [
                FakeTitledWindow(frame: window.frame, title: "Docs", url: "https://docs.com"),
                FakeTitledWindow(frame: window.frame, title: "Mail", url: "https://mail.com"),
            ]
        }
    )
    #expect(reads.addresses == [7: "https://docs.com", 8: "https://mail.com"])
}

@Test func anUnlistedTwinWithTheSameTitleIsUnreadable() {
    let twin = ScreenWindow(
        windowID: 8,
        processID: 12,
        title: "Docs",
        frame: window.frame,
        isOnScreen: false
    )
    let reads = BrowserWindowAddresses.reads(
        windows: [window, twin],
        inTime: { true },
        candidates: { _ in
            [FakeTitledWindow(frame: window.frame, title: "Docs", url: "https://docs.com")]
        }
    )
    #expect(reads.addresses.isEmpty)
    #expect(reads.unreadable == [7, 8])
}

@Test func aTitleThatChangedToAnUnlistedTwinsTitleDoesNotLendItsAddress() {
    let blockedOnAnotherSpace = ScreenWindow(
        windowID: 8,
        processID: 12,
        title: "Bank",
        frame: window.frame,
        isOnScreen: false
    )
    let reads = BrowserWindowAddresses.reads(
        windows: [window, blockedOnAnotherSpace],
        inTime: { true },
        candidates: { _ in
            [FakeTitledWindow(frame: window.frame, title: "Bank", url: "https://docs.com")]
        }
    )
    #expect(reads.addresses.isEmpty)
    #expect(reads.unreadable == [7, 8])
}

@Test func anUnlistedTwinOnAnotherSpaceIsLeftToItsTitleWhenTitlesPairOneToOne() {
    let otherSpace = ScreenWindow(
        windowID: 8,
        processID: 12,
        title: "Mail",
        frame: window.frame,
        isOnScreen: false
    )
    let reads = BrowserWindowAddresses.reads(
        windows: [window, otherSpace],
        inTime: { true },
        candidates: { _ in
            [FakeTitledWindow(frame: window.frame, title: "Docs", url: "https://docs.com")]
        }
    )
    #expect(reads.addresses == [7: "https://docs.com"])
    #expect(reads.unreadable.isEmpty)
}

@Test func fewerListedWindowsWithARepeatedTitleAreUnreadable() {
    let thirdWindow = ScreenWindow(
        windowID: 9,
        processID: 12,
        title: "Mail",
        frame: window.frame,
        isOnScreen: false
    )
    let otherSpace = ScreenWindow(
        windowID: 8,
        processID: 12,
        title: "Mail",
        frame: window.frame,
        isOnScreen: false
    )
    let reads = BrowserWindowAddresses.reads(
        windows: [window, otherSpace, thirdWindow],
        inTime: { true },
        candidates: { _ in
            [
                FakeTitledWindow(frame: window.frame, title: "Docs", url: "https://docs.com"),
                FakeTitledWindow(frame: window.frame, title: "Mail", url: "https://mail.com"),
            ]
        }
    )
    #expect(reads.addresses.isEmpty)
    #expect(reads.unreadable == [7, 8, 9])
}
