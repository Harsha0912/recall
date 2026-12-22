import RecallCore
import RecallScreen
import Testing

@testable import RecallKit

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

@Test func hearingABrowserLeavesOutPrivateWindowsWhateverTheSetting() {
    var list = ExclusionList.defaults
    list.recordsPrivateWindows = true
    list.recordsUnverifiedBrowserAudio = true
    #expect(SystemAudioPrivacy.exclusions(list, hearsBrowser: true) == .defaults)
    #expect(SystemAudioPrivacy.exclusions(list, hearsBrowser: false) == list)
}
