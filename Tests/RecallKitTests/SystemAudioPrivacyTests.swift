import CoreGraphics
import Testing

@testable import RecallKit
@testable import RecallScreen

@Test func theSilenceReasonNamesEveryKindOfWindowInDoubt() {
    let privacy = AudioPrivacy(
        excludedBundleIDs: [],
        doubts: [.privateWindow(app: "Google Chrome"), .blockedSite(app: "Google Chrome")]
    )

    let silence = SystemAudioPrivacy.silence(from: privacy)

    #expect(silence.everything)
    #expect(
        silence.reason == "a private window in Google Chrome and a blocked site in Google Chrome"
    )
}

private func browser(_ bundleID: String, _ name: String, _ doubts: [AudioDoubt]) -> BrowserDoubts {
    BrowserDoubts(processID: 30, bundleID: bundleID, name: name, doubts: doubts)
}

@Test func aChromeWindowInDoubtSilencesOnlyWhileChromePlays() {
    let doubts: [AudioDoubt] = [.unreadWindow(app: "Google Chrome")]
    let privacy = AudioPrivacy(
        excludedBundleIDs: [],
        doubts: doubts,
        browsers: [browser("com.google.Chrome", "Google Chrome", doubts)]
    )

    let silence = SystemAudioPrivacy.silence(from: privacy)

    #expect(!silence.everything)
    #expect(silence.whilePlaying.map(\.processID) == [30])
    #expect(silence.whilePlaying.first?.situation == "has a window that could not be read")
    #expect(
        silence.whilePlaying.first?.fallback == "a Google Chrome window that could not be read"
    )
}

@Test func safariAndFirefoxInDoubtStillSilenceEverything() {
    for (bundleID, name) in [("com.apple.Safari", "Safari"), ("org.mozilla.firefox", "Firefox")] {
        let doubts: [AudioDoubt] = [.privateWindow(app: name)]
        let privacy = AudioPrivacy(
            excludedBundleIDs: [],
            doubts: doubts,
            browsers: [browser(bundleID, name, doubts)]
        )

        let silence = SystemAudioPrivacy.silence(from: privacy)

        #expect(silence.everything)
        #expect(silence.whilePlaying.isEmpty)
        #expect(silence.reason == "a private window in \(name)")
    }
}

@Test func noAccessibilityStillSilencesEverything() {
    let privacy = AudioPrivacy(
        excludedBundleIDs: [],
        doubts: [.noAccessibility],
        browsers: [browser("com.google.Chrome", "Google Chrome", [.noAccessibility])]
    )

    let silence = SystemAudioPrivacy.silence(from: privacy)

    #expect(silence.everything)
    #expect(silence.reason == "Accessibility is not granted")
}

@Test(arguments: [false, true])
func aMappedBrowserNeverClearsAnUnmappedNamesake(mappedFirst: Bool) {
    let doubts: [AudioDoubt] = [.unreadWindow(app: "Reader")]
    let mapped = browser("com.google.Chrome", "Reader", doubts)
    let other = BrowserDoubts(
        processID: 31,
        bundleID: "com.example.reader",
        name: "Reader",
        doubts: doubts
    )
    let privacy = AudioPrivacy(
        excludedBundleIDs: [],
        doubts: doubts,
        browsers: mappedFirst ? [mapped, other] : [other, mapped]
    )

    let silence = SystemAudioPrivacy.silence(from: privacy)

    #expect(silence.everything)
    #expect(silence.reason == "a Reader window that could not be read")
    #expect(silence.whilePlaying.map(\.processID) == [30])
}

@Test func twoMappedNamesakesKeepBothPlaybackGuards() {
    let doubts: [AudioDoubt] = [.unreadWindow(app: "Reader")]
    let first = browser("com.google.Chrome", "Reader", doubts)
    var second = first
    second.processID = 31
    let privacy = AudioPrivacy(
        excludedBundleIDs: [],
        doubts: doubts,
        browsers: [first, second]
    )

    let silence = SystemAudioPrivacy.silence(from: privacy)

    #expect(!silence.everything)
    #expect(silence.whilePlaying.map(\.processID) == [30, 31])
}

private func detailsOfAWindowOnAnotherSpace(_ apps: [(String, String)]) -> [String] {
    let doubts = Set(apps.map { AudioDoubt.unreadWindow(app: $0.1) }).sorted()
    let window = WindowDoubt(
        window: ScreenWindow(
            windowID: 3,
            processID: 30,
            title: "Docs",
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            isOnScreen: false
        ),
        facts: nil
    )
    let privacy = AudioPrivacy(
        excludedBundleIDs: [],
        doubts: doubts,
        unreadWindows: Set(apps.map(\.1)).sorted().map {
            AppWindowDoubts(app: $0, windows: [window])
        },
        browsers: apps.map { browser($0.0, $0.1, [.unreadWindow(app: $0.1)]) }
    )
    return SystemAudioPrivacy.silence(from: privacy).details
}

@Test func theDetailsSayAnUnmappedBrowserSilencesSoundEvenWhileQuiet() {
    let details = detailsOfAWindowOnAnotherSpace([("com.apple.Safari", "Safari")])

    #expect(details.count == 1)
    #expect(
        details[0].hasSuffix("so all system audio is silenced, even while Safari is quiet")
    )
}

@Test func theDetailsSayAMappedBrowserSilencesSoundOnlyWhileItPlays() {
    let details = detailsOfAWindowOnAnotherSpace([
        ("com.google.Chrome", "Google Chrome"), ("com.apple.Safari", "Safari"),
    ])

    #expect(details.count == 2)
    #expect(details[0].hasSuffix("so system audio is silenced whenever Google Chrome plays sound"))
    #expect(details[1].hasSuffix("so all system audio is silenced, even while Safari is quiet"))
}

@Test(arguments: [false, true])
func theDetailsWarnAboutAllSoundWhenOnlyOneNamesakeIsMapped(mappedFirst: Bool) {
    let apps = [("com.google.Chrome", "Reader"), ("com.example.reader", "Reader")]
    let details = detailsOfAWindowOnAnotherSpace(mappedFirst ? apps : apps.reversed())

    #expect(details.count == 1)
    #expect(details[0].hasSuffix("so all system audio is silenced, even while Reader is quiet"))
}
