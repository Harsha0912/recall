import CoreGraphics
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallScreen

@Test func aFindingTellsTheKindAndSizeOfAWindowButNeverItsNameOrAddress() {
    let safari = ScreenApp(processID: 20, bundleID: "com.apple.Safari", name: "Safari")
    let chrome = ScreenApp(processID: 30, bundleID: "com.google.Chrome", name: "Google Chrome")
    let page = CGRect(x: 0, y: 25, width: 1_000, height: 700)
    let windows = [
        ScreenWindow(windowID: 1, processID: 20, title: "Garden", frame: page),
        ScreenWindow(
            windowID: 2,
            processID: 20,
            title: "",
            frame: CGRect(x: 0, y: 0, width: 500.4, height: 500),
            isOnScreen: false
        ),
        ScreenWindow(
            windowID: 3,
            processID: 20,
            title: "Secret plan",
            frame: page,
            layer: 3
        ),
        ScreenWindow(windowID: 4, processID: 30, title: "Diary", frame: page),
    ]
    let privacy = AudioPrivacySurvey.privacy(
        apps: [safari, chrome],
        windows: windows,
        reads: BrowserWindowReads(
            addresses: [1: "https://garden.example.com", 3: "https://blocked.example.com"],
            accessibilityTitles: [1: ["Garden"], 3: ["Secret plan"]]
        ),
        exclusions: ExclusionList(
            bundleIDs: [],
            hosts: ["blocked.example.com"],
            privateWindowMarkers: ["Private"]
        )
    )
    #expect(
        SystemAudioPrivacy.silence(from: privacy).findings == [
            "com.apple.Safari": [
                "unreadable window, 500x500, layer 0, not on screen, without a title",
                "blocked site, 1000x700, layer 3, on screen, with a title",
            ],
            "com.google.Chrome": ["unreadable window, 1000x700, layer 0, on screen, with a title"],
        ]
    )
}
