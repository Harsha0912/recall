import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private struct AXWindow: WindowAddressSource {
    var frame: CGRect?
    var title: String?
    var url: String?
    func address() -> String? { url }
}

private let chrome = ScreenApp(processID: 12, bundleID: "com.google.Chrome", name: "Google Chrome")
private let place = CGRect(x: 100, y: 100, width: 900, height: 600)

@Test func audioDoubtsAWindowWithAnAllowedAddressButNoAccessibilityTitle() {
    let window = ScreenWindow(windowID: 1, processID: 12, title: "Plain page", frame: place)
    var reads = BrowserWindowReads()
    reads.addresses[1] = "https://plain.example.com/"
    for titles in [[""], nil] {
        reads.accessibilityTitles[1] = titles
        let audio = AudioPrivacySurvey.privacy(
            apps: [chrome],
            windows: [window],
            reads: reads,
            exclusions: .defaults
        )
        #expect(audio.doubts == [.unreadWindow(app: "Google Chrome")])
    }
    reads.accessibilityTitles[1] = ["Plain page - Google Chrome"]
    let cleared = AudioPrivacySurvey.privacy(
        apps: [chrome],
        windows: [window],
        reads: reads,
        exclusions: .defaults
    )
    #expect(cleared.doubts.isEmpty)
}

@Test func aLoneWindowIsNotReadThroughAnAccessibilityWindowWithAnotherTitle() {
    let window = ScreenWindow(windowID: 1, processID: 12, title: "Plain page", frame: place)
    let other = AXWindow(
        frame: place,
        title: "Other page - Google Chrome",
        url: "https://a.example"
    )
    #expect(BrowserWindowAddresses.reading(of: window, among: [other]) == .unreadable)
    let marked = AXWindow(frame: place, title: "New Tab - Google Chrome (Incognito)", url: nil)
    let reads = BrowserWindowAddresses.reads(
        windows: [window],
        inTime: { true },
        candidates: { _ in [marked] }
    )
    #expect(reads.titlePrivacy(of: 1, exclusions: .defaults) == .privateWindow)
    let same = AXWindow(frame: place, title: "Plain page - Google Chrome", url: "https://a.example")
    #expect(
        BrowserWindowAddresses.reading(of: window, among: [same]) == .address("https://a.example")
    )
}
