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
private let song = "https://music.example.com"
private let bank = "https://bank.example.com"
private let rules = ExclusionList(
    bundleIDs: [],
    hosts: ["bank.example.com"],
    privateWindowMarkers: ["Incognito"]
)

private func window(
    _ windowID: UInt32,
    _ title: String,
    in browser: String = "com.google.Chrome"
) -> ScreenWindow {
    var window = ScreenWindow(windowID: windowID, processID: 12, title: title, frame: place)
    window.titleWithoutSoundMark = SoundMark.removed(from: title, bundleID: browser)
    return window
}

private func read(_ windows: [ScreenWindow], _ listed: [Listed]) -> BrowserWindowReads {
    BrowserWindowAddresses.reads(windows: windows, inTime: { true }, candidates: { _ in listed })
}

private func recorded(_ windows: [ScreenWindow], _ listed: [Listed]) -> Set<UInt32> {
    recorded(windows, reads: read(windows, listed))
}

private func recorded(_ windows: [ScreenWindow], reads: BrowserWindowReads) -> Set<UInt32> {
    let plan = CaptureFilterPlan.make(
        apps: [chrome],
        windows: windows,
        exclusions: rules,
        ownProcessID: 99,
        browserReads: reads
    )
    return Set(plan.clearedBrowserWindows.keys)
}

@Test(arguments: ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser"], ["🔊", "🔇"])
func theBrowsersOwnMarkIsRemovedFromTheEnd(browser: String, mark: String) {
    #expect(SoundMark.removed(from: "Song \(mark)", bundleID: browser) == "Song")
    #expect(SoundMark.removed(from: "\(mark) Song \(mark)", bundleID: browser) == "\(mark) Song")
    #expect(SoundMark.removed(from: "Song \(mark) \(mark)", bundleID: browser) == "Song \(mark)")
}

@Test(arguments: [
    "Song", "Song🔊", "🔊 Song", "Song 🔊 ", "Song 🔊 live", "Song 🔴", " 🔊", "🔊", "",
])
func anythingElseInATitleStays(title: String) {
    #expect(SoundMark.removed(from: title, bundleID: "com.google.Chrome") == nil)
}

@Test(arguments: [
    "com.apple.Safari", "org.mozilla.firefox", "com.google.Chrome.canary",
    "com.google.Chrome.app.meet", "com.example.player", "",
])
func otherAppsKeepTheMarkInTheirTitles(bundleID: String) {
    #expect(SoundMark.removed(from: "Song 🔊", bundleID: bundleID) == nil)
    let reads = read(
        [window(7, "Song 🔊", in: bundleID)],
        [Listed(title: "Song - Audio playing - Player", url: song)]
    )
    #expect(reads.addresses.isEmpty)
    #expect(reads.unreadable == [7])
}

@Test(arguments: ["Song", "Song 🔊", "Song 🔇"], ["", " - Audio playing", " - Camera recording"])
func anAllowedPageIsRecordedWhileATabHasSound(listed: String, words: String) {
    #expect(
        recorded([window(7, listed)], [Listed(title: "Song\(words) - Google Chrome", url: song)])
            == [7]
    )
}

@Test func aPrivateWindowOrABlockedSiteWithSoundIsLeftOut() {
    let hidden = Listed(title: "Song - Audio playing - Google Chrome (Incognito)", url: song)
    let blocked = Listed(title: "Song - Audio playing - Google Chrome", url: bank)
    let unread = Listed(title: "Song - Audio playing - Google Chrome", url: nil)
    for listed in [hidden, blocked, unread] {
        #expect(recorded([window(7, "Song 🔊")], [listed]).isEmpty)
    }
    let reads = read([window(7, "Song 🔊")], [hidden])
    #expect(reads.titlePrivacy(of: 7, exclusions: rules) == .privateWindow)
}

@Test(arguments: ["Song 🔊", "🔊 Song", "🔊 Song 🔊"])
func aPageThatWritesTheMarkItselfIsReadAsItself(title: String) {
    let page = Listed(title: "\(title) - Google Chrome", url: song)
    #expect(recorded([window(7, title)], [page]) == [7])
    #expect(recorded([window(7, "\(title) 🔊")], [page]) == [7])
    let hidden = Listed(title: "\(title) - Google Chrome (Incognito)", url: song)
    let blocked = Listed(title: "\(title) - Google Chrome", url: bank)
    for listed in [hidden, blocked] {
        #expect(recorded([window(7, title)], [listed]).isEmpty)
        #expect(recorded([window(7, "\(title) 🔊")], [listed]).isEmpty)
    }
}

@Test func windowsThatDifferOnlyByTheMarkAreNeverMixedUp() {
    let windows = [window(7, "Song 🔊"), window(8, "Song")]
    let playing = "Song - Audio playing - Google Chrome"
    let quiet = "Song - Google Chrome"
    let written = "Song 🔊 - Google Chrome"
    for (first, second) in [(playing, quiet), (written, quiet), (quiet, playing)] {
        let blocked = [Listed(title: first, url: bank), Listed(title: second, url: song)]
        #expect(recorded(windows, blocked).isEmpty)
        #expect(recorded(windows, blocked.reversed()).isEmpty)
        let hidden = [
            Listed(title: first + " (Incognito)", url: song), Listed(title: second, url: song),
        ]
        #expect(recorded(windows, hidden).isEmpty)
        #expect(recorded(windows, hidden.reversed()).isEmpty)
    }
}

@Test func aNewTitleWaitsForACheckWhenSoundStartsOrStops() {
    for (checked, shown) in [("Song", "Song 🔊"), ("Song 🔊", "Song")] {
        var plan = CaptureFilterPlan(includedProcessIDs: [12], exceptedWindowIDs: [])
        plan.browserProcessIDs = [12]
        plan.clearedBrowserWindows = [7: checked]
        let now = OnScreenWindow(windowID: 7, processID: 12, title: shown, frame: place)
        let gate = CaptureGate(exclusions: rules, listWindows: { [now] })
        gate.filterApplied(plan, exclusions: rules)
        #expect(!gate.allowsFrame(onDisplayAt: place))
    }
}

@Test func everyChangeOfSoundReadsThePageAgain() {
    let records = WindowRecords()
    let quiet = "Song - Google Chrome"
    let playing = "Song - Audio playing - Google Chrome"
    func look(_ listed: String, _ title: String, _ url: String) -> Set<UInt32> {
        let windows = [window(7, listed)]
        let reads = records.browserReads(
            windows: windows,
            browserPIDs: [12],
            inTime: { true },
            candidates: { _ in [Listed(title: title, url: url)] }
        )
        return recorded(windows, reads: reads)
    }
    #expect(look("Song", quiet, song) == [7])
    #expect(look("Song 🔊", quiet, song) == [7])
    #expect(look("Song 🔊", playing, song) == [7])
    #expect(look("Song", playing, song) == [7])
    #expect(look("Song 🔊", playing, bank).isEmpty)
    #expect(look("Song 🔊", playing + " (Incognito)", song).isEmpty)
    #expect(look("Song", quiet, bank).isEmpty)
    #expect(look("Song", quiet, song) == [7])
}
