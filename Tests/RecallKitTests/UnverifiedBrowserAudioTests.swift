import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallScreen

private let bothSettings = #"{"recordPrivateWindows":true,"recordUnverifiedBrowserAudio":true}"#

private func survey(
    _ json: String,
    browser: String = "com.google.Chrome",
    trusted: Bool = true,
    blocked: Bool = false
) throws -> AudioPrivacy {
    let settings = try UserSettings.decode(from: Data(json.utf8))
    let config = RecallConfig(dataDirectory: FileManager.default.temporaryDirectory)
    var exclusions = try settings.applied(to: config).exclusions
    exclusions.bundleIDs.insert("com.example.Excluded")
    exclusions.hosts.append("bank.example")
    var windows = [ScreenWindow(windowID: 1, processID: 30, title: "Docs")]
    var reads = BrowserWindowReads(unreadable: [1], trusted: trusted)
    if blocked {
        windows.append(ScreenWindow(windowID: 2, processID: 30, title: "Account"))
        reads.addresses[2] = "https://bank.example"
    }
    return AudioPrivacySurvey.privacy(
        apps: [ScreenApp(processID: 30, bundleID: browser, name: "Browser", kind: .browser)],
        windows: windows,
        reads: reads,
        exclusions: exclusions
    )
}

@Test(arguments: [
    "{}",
    #"{"recordPrivateWindows":true}"#,
    #"{"recordUnverifiedBrowserAudio":true}"#,
    #"{"recordPrivateWindows":false,"recordUnverifiedBrowserAudio":true}"#,
    #"{"recordPrivateWindows":true,"recordUnverifiedBrowserAudio":false}"#,
])
func anUnreadOnscreenWindowKeepsItsPlaybackGuardUnlessBothSettingsAreOn(json: String) throws {
    let silence = SystemAudioPrivacy.silence(from: try survey(json))
    #expect(silence.whilePlaying.map(\.processID) == [30])
}

@Test(arguments: ["com.google.Chrome", "com.apple.Safari"])
func bothSettingsKeepAudioAcrossUnreadWindowsAndStillExcludeApps(browser: String) throws {
    let silence = SystemAudioPrivacy.silence(from: try survey(bothSettings, browser: browser))
    #expect(!silence.everything)
    #expect(silence.whilePlaying.isEmpty)
    #expect(silence.details.isEmpty)
    #expect(silence.bundleIDs.contains("com.example.Excluded"))
}

@Test func aKnownBlockedAddressStillGuardsTheSameBrowserWithBothSettingsOn() throws {
    let silence = SystemAudioPrivacy.silence(from: try survey(bothSettings, blocked: true))
    #expect(silence.whilePlaying.map(\.processID) == [30])
    #expect(silence.whilePlaying.first?.fallback == "a blocked site in Browser")
}

@Test func missingAccessibilityStillSilencesAudioWithBothSettingsOn() throws {
    let silence = SystemAudioPrivacy.silence(from: try survey(bothSettings, trusted: false))
    #expect(silence.everything)
    #expect(silence.reason == "Accessibility is not granted")
}

@Test(arguments: [
    ("{}", true),
    (#"{"recordUnverifiedBrowserAudio":true}"#, true),
    (#"{"recordPrivateWindows":true}"#, false),
    (bothSettings, false),
])
func anAllowedChromeCallWithAnUnreadWindowOnAnotherSpace(json: String, guarded: Bool) throws {
    let settings = try UserSettings.decode(from: Data(json.utf8))
    let config = RecallConfig(dataDirectory: FileManager.default.temporaryDirectory)
    let privacy = AudioPrivacySurvey.privacy(
        apps: [
            ScreenApp(processID: 30, bundleID: "com.google.Chrome", name: "Chrome", kind: .browser)
        ],
        windows: [
            ScreenWindow(windowID: 1, processID: 30, title: "Call"),
            ScreenWindow(windowID: 2, processID: 30, title: "Docs", isOnScreen: false),
        ],
        reads: BrowserWindowReads(
            addresses: [1: "https://call.example"],
            unreadable: [2],
            accessibilityTitles: [1: ["Call"]]
        ),
        exclusions: try settings.applied(to: config).exclusions
    )
    let silence = SystemAudioPrivacy.silence(from: privacy)
    #expect(!silence.everything)
    #expect(silence.whilePlaying.map(\.processID) == (guarded ? [30] : []))
}
