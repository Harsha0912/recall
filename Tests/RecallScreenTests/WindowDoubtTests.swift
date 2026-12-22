import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

private let chrome = ScreenApp(processID: 12, bundleID: "com.google.Chrome", name: "Google Chrome")
private let normalFrame = CGRect(x: 0, y: 0, width: 800, height: 600)

private struct FakeCandidate: WindowAddressSource {
    var frame: CGRect?
    var title: String?
    var minimized: Bool?
    var result: PageWalk

    func address() -> String? { result.page.address }
    func walk() -> PageWalk { result }
}

private func lines(
    _ windows: [ScreenWindow],
    candidates: [FakeCandidate] = [],
    inTime: @escaping () -> Bool = { true }
) -> [String] {
    survey(windows, candidates: candidates, inTime: inTime).unreadWindows.map {
        $0.line(silencesEverything: false)
    }
}

private func survey(
    _ windows: [ScreenWindow],
    candidates: [FakeCandidate],
    inTime: () -> Bool = { true }
) -> AudioPrivacy {
    let reads = BrowserWindowAddresses.reads(
        windows: windows,
        inTime: inTime,
        candidates: { _ in candidates }
    )
    return AudioPrivacySurvey.privacy(
        apps: [chrome],
        windows: windows,
        reads: reads,
        exclusions: .defaults
    )
}

@Test func aWindowAccessibilityNeverListedSaysSo() {
    let otherSpace = ScreenWindow(
        windowID: 3,
        processID: 12,
        title: "Docs",
        frame: normalFrame,
        isOnScreen: false
    )

    #expect(
        lines([otherSpace]) == [
            "Google Chrome: 1 window in doubt (not on screen, minimized unknown, layer 0, "
                + "normal size, Accessibility did not list it). It is probably on another "
                + "Space, where Recall cannot read a window, so system audio is silenced "
                + "whenever Google Chrome plays sound"
        ]
    )
}

@Test func onlyTheWindowsThatLookLikeAnotherSpaceAreCountedInThePlainSentence() {
    let otherSpace = ScreenWindow(
        windowID: 3,
        processID: 12,
        title: "Docs",
        frame: normalFrame,
        isOnScreen: false
    )
    let onScreen = ScreenWindow(windowID: 4, processID: 12, title: "App", frame: normalFrame)

    let line = lines([otherSpace, onScreen]).first ?? ""

    #expect(line.hasPrefix("Google Chrome: 2 windows in doubt ("))
    #expect(
        line.hasSuffix(
            ". 1 is probably on another Space, where Recall cannot read a window, "
                + "so system audio is silenced whenever Google Chrome plays sound"
        )
    )
    #expect(lines([onScreen]).first?.contains("another Space") == false)
}

@Test func aListedWindowWithNoAddressFieldSaysSo() {
    let window = ScreenWindow(windowID: 4, processID: 12, title: "App", frame: normalFrame)
    let candidate = FakeCandidate(
        frame: normalFrame,
        title: "App",
        minimized: false,
        result: PageWalk(page: .unread)
    )

    #expect(
        lines([window], candidates: [candidate]) == [
            "Google Chrome: 1 window in doubt (on screen, not minimized, layer 0, normal size, "
                + "no address field found)"
        ]
    )
}

@Test func anUnreadAddressFieldAndAWalkCutShortSaySo() {
    let window = ScreenWindow(windowID: 5, processID: 12, title: "Feed", frame: normalFrame)
    let candidate = FakeCandidate(
        frame: normalFrame,
        title: "Feed",
        minimized: false,
        result: PageWalk(page: .unread, foundAddressField: true, hitLimit: true)
    )

    #expect(
        lines([window], candidates: [candidate]) == [
            "Google Chrome: 1 window in doubt (on screen, not minimized, layer 0, normal size, "
                + "address field found, its value could not be read, "
                + "the walk hit its node or time limit)"
        ]
    )
}

@Test func aMinimizedWindowAndAPopupSayWhatTheyAre() {
    let minimized = ScreenWindow(
        windowID: 6,
        processID: 12,
        title: "Mail",
        frame: normalFrame,
        isOnScreen: false
    )
    let popup = ScreenWindow(
        windowID: 7,
        processID: 12,
        title: "Sign in",
        frame: CGRect(x: 10, y: 10, width: 80, height: 60),
        layer: 3
    )
    let candidates = [
        FakeCandidate(frame: nil, title: "Mail", minimized: true, result: PageWalk(page: .unread)),
        FakeCandidate(
            frame: popup.frame,
            title: "Sign in",
            minimized: false,
            result: PageWalk(page: .unread, foundAddressField: true, readAddressField: true)
        ),
    ]

    #expect(
        lines([minimized, popup], candidates: candidates) == [
            "Google Chrome: 2 windows in doubt (not on screen, minimized, layer 0, normal size, "
                + "Accessibility listed it but no single match was walked, "
                + "missing Accessibility frame; on screen, not minimized, layer 3, small, "
                + "address field found, its value was read)"
        ]
    )
}

@Test func windowsTheSurveyHadNoTimeForAreCountedTogether() {
    let windows = (8...9).map {
        ScreenWindow(windowID: UInt32($0), processID: 12, title: "Tab \($0)", frame: normalFrame)
    }

    #expect(
        lines(windows, inTime: { false }) == [
            "Google Chrome: 2 windows in doubt (2 like this: on screen, minimized unknown, "
                + "layer 0, normal size, the survey ran out of time before it)"
        ]
    )
}

@Test func twoWindowsInOnePlaceSayTheyShareAFrame() {
    let windows = (10...11).map {
        ScreenWindow(windowID: UInt32($0), processID: 12, title: "Same", frame: normalFrame)
    }
    let candidate = FakeCandidate(
        frame: normalFrame,
        title: "Same",
        result: PageWalk(page: .address("https://docs.example.com"))
    )

    let described = lines(windows, candidates: [candidate])

    #expect(described.count == 1)
    #expect(described[0].hasSuffix("ambiguous window match, same frame as another window)"))
}

@Test func onlyUnreadWindowsAreDescribed() {
    let incognito = ScreenWindow(
        windowID: 12,
        processID: 12,
        title: "Docs (Incognito)",
        frame: normalFrame
    )

    #expect(lines([incognito]).isEmpty)
}

@Test func aListedMismatchExplainsTheDoubtWithoutRevealingTheWindow() {
    let moved = normalFrame.offsetBy(dx: 80, dy: 0)
    let cases: [(String, String?, CGRect?, String)] = [
        ("", "Docs", normalFrame, "empty screen capture title"),
        ("Docs", nil, normalFrame, "missing Accessibility title"),
        ("Docs", "", normalFrame, "missing Accessibility title"),
        ("Docs", "Mail", normalFrame, "titles differ"),
        ("Docs", "Docs", nil, "missing Accessibility frame"),
        ("Docs", "Docs", moved, "window frames differ"),
    ]
    for (title, candidateTitle, frame, reason) in cases {
        let window = ScreenWindow(windowID: 17, processID: 12, title: title, frame: normalFrame)
        let candidate = FakeCandidate(
            frame: frame,
            title: candidateTitle,
            result: PageWalk(page: .address("https://docs.example.com"))
        )
        let result = survey([window], candidates: [candidate])
        #expect(result.doubts == [.unreadWindow(app: "Google Chrome")])
        #expect(
            result.unreadWindows.map { $0.line(silencesEverything: false) } == [
                "Google Chrome: 1 window in doubt (on screen, minimized unknown, layer 0, "
                    + "normal size, Accessibility listed it but no single match was walked, "
                    + "\(reason))"
            ]
        )
    }
}
