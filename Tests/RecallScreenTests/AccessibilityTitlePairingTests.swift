import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

private struct TitledAXWindow: WindowAddressSource {
    var frame: CGRect?
    var title: String?
    var url: String?
    func address() -> String? { url }
}

private let place = CGRect(x: 40, y: 60, width: 900, height: 400)

private func twins(_ first: String, _ second: String) -> [ScreenWindow] {
    [
        ScreenWindow(windowID: 7, processID: 12, title: first, frame: place),
        ScreenWindow(windowID: 8, processID: 12, title: second, frame: place),
    ]
}

private func read(_ windows: [ScreenWindow], _ candidates: [TitledAXWindow])
    -> BrowserWindowReads
{
    BrowserWindowAddresses.reads(
        windows: windows,
        inTime: { true },
        candidates: { _ in candidates }
    )
}

@Test func chromeTwinsArePairedAlthoughAccessibilityAddsTheAppName() {
    let reads = read(
        twins("Docs", "Mail"),
        [
            TitledAXWindow(
                frame: place,
                title: "Mail - Google Chrome",
                url: "https://mail.example.com"
            ),
            TitledAXWindow(
                frame: place,
                title: "Docs - Google Chrome",
                url: "https://docs.example.com"
            ),
        ]
    )
    #expect(reads.addresses == [7: "https://docs.example.com", 8: "https://mail.example.com"])
    #expect(reads.unreadable.isEmpty)
}

@Test func anIncognitoTwinIsPairedWithItsOwnAccessibilityWindow() {
    let reads = read(
        twins("Docs", "Mail"),
        [
            TitledAXWindow(
                frame: place,
                title: "Mail - Google Chrome (Incognito)",
                url: "https://mail.example.com"
            ),
            TitledAXWindow(
                frame: place,
                title: "Docs - Google Chrome - Work",
                url: "https://docs.example.com"
            ),
        ]
    )
    #expect(reads.addresses == [7: "https://docs.example.com", 8: "https://mail.example.com"])
    #expect(reads.accessibilityTitles[8] == ["Mail - Google Chrome (Incognito)"])
    #expect(reads.accessibilityTitles[7] == ["Docs - Google Chrome - Work"])
}

@Test func aShorterTitleIsNotPairedWithALongerPageTitleThatStartsTheSame() {
    let reads = read(
        twins("Docs", "Docs plan"),
        [
            TitledAXWindow(
                frame: place,
                title: "Docs plan - Google Chrome (Incognito)",
                url: "https://plan.example.com"
            ),
            TitledAXWindow(
                frame: place,
                title: "Docs - Google Chrome",
                url: "https://docs.example.com"
            ),
        ]
    )
    #expect(reads.addresses == [7: "https://docs.example.com", 8: "https://plan.example.com"])
    #expect(reads.accessibilityTitles[7] == ["Docs - Google Chrome"])
}

@Test func sameTitledTwinsShareEveryAccessibilityTitleSoAPrivateOneMarksBoth() {
    let reads = read(
        twins("Docs", "Docs"),
        [
            TitledAXWindow(
                frame: place,
                title: "Docs - Google Chrome",
                url: "https://docs.example.com"
            ),
            TitledAXWindow(
                frame: place,
                title: "Docs - Google Chrome (Incognito)",
                url: "https://docs.example.com"
            ),
        ]
    )
    #expect(reads.addresses == [7: "https://docs.example.com", 8: "https://docs.example.com"])
    #expect(reads.titlePrivacy(of: 7, exclusions: .defaults) == .privateWindow)
    #expect(reads.titlePrivacy(of: 8, exclusions: .defaults) == .privateWindow)
}

@Test func firefoxTwinsWithAnEmDashSuffixArePaired() {
    let reads = read(
        twins("Docs", "Mail"),
        [
            TitledAXWindow(
                frame: place,
                title: "Mail — Mozilla Firefox Private Browsing",
                url: "https://mail.example.com"
            ),
            TitledAXWindow(
                frame: place,
                title: "Docs — Mozilla Firefox",
                url: "https://docs.example.com"
            ),
        ]
    )
    #expect(reads.addresses == [7: "https://docs.example.com", 8: "https://mail.example.com"])
}

@Test(arguments: [
    ("Quarterly plan", "Quarterly plan - Google Chrome", true),
    ("Quarterly plan", "Quarterly plan - Google Chrome (Incognito)", true),
    ("Quarterly plan", "Quarterly plan - Google Chrome - Work", true),
    ("Quarterly plan", "Quarterly plan - Microsoft Edge", true),
    ("Quarterly plan", "Quarterly plan - InPrivate - Microsoft Edge", true),
    ("Quarterly plan", "Quarterly plan - Brave (Private)", true),
    ("Quarterly plan", "Quarterly plan", true),
    ("Quarterly plan — Mozilla Firefox", "Quarterly plan — Mozilla Firefox", true),
    ("Quarterly plan", "Quarterly plan — Mozilla Firefox Private Browsing", true),
    ("Quarterly plan", "Quarterly planning - Google Chrome", false),
    ("plan", "Quarterly plan - Google Chrome", false),
    ("", "New Tab - Google Chrome (Incognito)", false),
    ("", "", false),
])
func accessibilityTitlesMatchTheWindowListTitleTheyExtend(
    windowList: String,
    accessibility: String,
    matches: Bool
) {
    #expect(
        BrowserWindowAddresses.titleMatches(accessibility: accessibility, windowList: windowList)
            == matches
    )
}
