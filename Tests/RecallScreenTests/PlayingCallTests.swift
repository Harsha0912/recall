import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

private struct Listed: WindowAddressSource {
    var frame: CGRect? = place
    var title: String?
    var url: String?
    func address() -> String? { url }
}

private let place = CGRect(x: 40, y: 60, width: 900, height: 400)
private let chrome = ScreenApp(processID: 12, bundleID: "com.google.Chrome", name: "Google Chrome")
private let rules = ExclusionList(
    bundleIDs: [],
    hosts: ["bank.example.com"],
    privateWindowMarkers: ["Incognito"]
)

struct PlayingCallTests {
    private func doubts(_ listed: Listed) -> [AudioDoubt] {
        let window = ScreenWindow(
            windowID: 7,
            processID: 12,
            title: "Meet - abc-defg-hij \u{1F50A}",
            frame: place
        ).marked(by: chrome.bundleID)
        let reads = BrowserWindowAddresses.reads(
            windows: [window],
            inTime: { true },
            candidates: { _ in [listed] }
        )
        return AudioPrivacySurvey.privacy(
            apps: [chrome],
            windows: [window],
            reads: reads,
            exclusions: rules
        ).doubts
    }

    @Test func aMeetTabThatPlaysDoesNotSilenceItself() {
        let words = " - Microphone recording - Audio playing - Google Chrome"
        let title = "Meet - abc-defg-hij" + words
        let room = "https://meet.google.com/abc-defg-hij"
        #expect(doubts(Listed(title: title, url: room)).isEmpty)
        #expect(
            doubts(Listed(title: title + " (Incognito)", url: room))
                == [.privateWindow(app: "Google Chrome")]
        )
        #expect(
            doubts(Listed(title: title, url: "https://bank.example.com"))
                == [.blockedSite(app: "Google Chrome")]
        )
    }
}
