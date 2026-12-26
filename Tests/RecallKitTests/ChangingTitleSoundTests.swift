import CoreGraphics
import RecallAudio
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallScreen

private struct Listed: WindowAddressSource {
    var frame: CGRect? = place
    var title: String?
    var url = "https://tea.example.com"
    func address() -> String? { url }
}

private let place = CGRect(x: 0, y: 25, width: 1_000, height: 700)
private let rules = ExclusionList(
    bundleIDs: [],
    hosts: ["bank.example.com"],
    privateWindowMarkers: ["Incognito"]
)

private func silence(
    windowList: String,
    accessibility: String,
    url: String = "https://tea.example.com",
    bundleID: String = "com.google.Chrome"
) -> AudioSilence {
    let window = ScreenWindow(windowID: 7, processID: 12, title: windowList, frame: place)
    let reads = BrowserWindowAddresses.reads(
        windows: [window],
        inTime: { true },
        candidates: { _ in [Listed(title: accessibility, url: url)] }
    )
    return SystemAudioPrivacy.silence(
        from: AudioPrivacySurvey.privacy(
            apps: [ScreenApp(processID: 12, bundleID: bundleID, name: "Browser")],
            windows: [window],
            reads: reads,
            exclusions: rules
        )
    )
}

@Test func aTitleThatChangesBetweenTheTwoReadsMayClearUp() {
    let changed = silence(windowList: "1:00 Tea", accessibility: "0:59 Tea")
    #expect(!changed.everything)
    #expect(changed.whilePlaying.map(\.bundleID) == ["com.google.Chrome"])
    #expect(changed.unreadOnly == ["com.google.Chrome"])

    let safari = silence(
        windowList: "1:00 Tea",
        accessibility: "0:59 Tea",
        bundleID: "com.apple.Safari"
    )
    #expect(safari.everything)
    #expect(safari.everySoundUnreadOnly)
    #expect(safari.unreadOnly == ["com.apple.Safari"])

    let settled = silence(windowList: "0:59 Tea", accessibility: "0:59 Tea")
    #expect(!settled.everything)
    #expect(settled.whilePlaying.isEmpty)
    #expect(settled.unreadOnly.isEmpty)
}

@Test(arguments: ["com.google.Chrome", "com.apple.Safari"])
func aPrivateOrBlockedWindowNeverCountsAsOnlyUnreadable(bundleID: String) {
    let hidden = [
        silence(
            windowList: "1:00 Tea",
            accessibility: "1:00 Tea - Incognito",
            bundleID: bundleID
        ),
        silence(
            windowList: "1:00 Tea",
            accessibility: "1:00 Tea",
            url: "https://bank.example.com",
            bundleID: bundleID
        ),
    ]
    for silence in hidden {
        #expect(silence.everything || !silence.whilePlaying.isEmpty)
        #expect(silence.unreadOnly.isEmpty)
        #expect(!silence.everySoundUnreadOnly)
    }
}

@Test func onePrivateWindowDecidesForEveryCopyOfItsBrowser() {
    let unread = AudioDoubt.unreadWindow(app: "Google Chrome")
    let hidden = AudioDoubt.privateWindow(app: "Google Chrome")
    let privacy = AudioPrivacy(
        excludedBundleIDs: [],
        doubts: [unread, hidden],
        browsers: [[unread], [hidden]].enumerated().map { index, doubts in
            BrowserDoubts(
                processID: Int32(30 + index),
                bundleID: "com.google.Chrome",
                name: "Google Chrome",
                doubts: doubts
            )
        }
    )
    #expect(SystemAudioPrivacy.silence(from: privacy).unreadOnly.isEmpty)
}
