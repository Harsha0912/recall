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
private let notes = ScreenApp(processID: 10, bundleID: "com.apple.Notes", name: "Notes")
private let corner = CGRect(x: 1_100, y: 700, width: 900, height: 400)
private let front = CGRect(x: 0, y: 0, width: 1_000, height: 700)

private func survey(
    _ windows: [ScreenWindow],
    apps: [ScreenApp] = [notes, chrome],
    candidates: [AXWindow]
) -> (plan: CaptureFilterPlan, audio: AudioPrivacy, reads: BrowserWindowReads) {
    let browserWindows = windows.filter { $0.processID != notes.processID }
    let reads = BrowserWindowAddresses.reads(
        windows: browserWindows,
        inTime: { true },
        candidates: { _ in candidates }
    )
    return planned(windows, apps: apps, reads: reads)
}

private func planned(
    _ windows: [ScreenWindow],
    apps: [ScreenApp] = [notes, chrome],
    reads: BrowserWindowReads
) -> (plan: CaptureFilterPlan, audio: AudioPrivacy, reads: BrowserWindowReads) {
    let plan = CaptureFilterPlan.make(
        apps: apps,
        windows: windows,
        exclusions: .defaults,
        ownProcessID: 1,
        browserReads: reads
    )
    let audio = AudioPrivacySurvey.privacy(
        apps: apps,
        windows: windows,
        reads: reads,
        exclusions: .defaults
    )
    return (plan, audio, reads)
}

@Test func aBackgroundIncognitoWindowWhoseListTitleHasNoMarkerIsLeftOut() {
    let docs = ScreenWindow(windowID: 1, processID: 12, title: "Team notes", frame: front)
    let incognito = ScreenWindow(windowID: 2, processID: 12, title: "Plain page", frame: corner)
    let result = survey(
        [docs, incognito],
        candidates: [
            AXWindow(
                frame: front,
                title: "Team notes - Google Chrome",
                url: "https://docs.example.com"
            ),
            AXWindow(
                frame: corner,
                title: "Plain page - Google Chrome (Incognito)",
                url: "http://plain.example.com/"
            ),
        ]
    )
    #expect(result.reads.addresses[2] == "http://plain.example.com/")
    #expect(result.plan.exceptedWindowIDs == [2])
    #expect(result.plan.clearedBrowserWindows == [1: "Team notes"])
    #expect(result.audio.doubt == .privateWindow(app: "Google Chrome"))
    #expect(result.plan.videoDoubts == [.privateWindow(app: "Google Chrome")])
}

@Test func aNewBackgroundWindowWithNoListTitleYetIsLeftOut() {
    let untitled = ScreenWindow(windowID: 3, processID: 12, title: "", frame: corner)
    let marked = survey(
        [untitled],
        candidates: [
            AXWindow(
                frame: corner,
                title: "New Incognito Tab - Google Chrome (Incognito)",
                url: "http://plain.example.com/"
            )
        ]
    )
    #expect(marked.plan.exceptedWindowIDs == [3])
    #expect(marked.audio.doubt == .privateWindow(app: "Google Chrome"))

    let bare = survey(
        [untitled],
        candidates: [AXWindow(frame: corner, title: "", url: "http://plain.example.com/")]
    )
    #expect(bare.plan.exceptedWindowIDs == [3])
    #expect(bare.plan.clearedBrowserWindows.isEmpty)
    #expect(bare.plan.videoDoubts == [.unreadWindow(app: "Google Chrome")])
}

@Test func aWindowAccessibilityHasNotListedYetIsLeftOut() {
    let fresh = ScreenWindow(windowID: 4, processID: 12, title: "Plain page", frame: corner)
    let result = survey([fresh], candidates: [])
    #expect(result.plan.exceptedWindowIDs == [4])
    #expect(result.audio.doubt == .unreadWindow(app: "Google Chrome"))
    #expect(result.plan.videoDoubts == [.unreadWindow(app: "Google Chrome")])
}

@Test func companionStripsAndTinyWindowsAreLeftOutOfTheVideoButNotReported() {
    let main = ScreenWindow(windowID: 5, processID: 12, title: "Docs", frame: front)
    let strip = ScreenWindow(
        windowID: 6,
        processID: 12,
        title: "",
        frame: CGRect(x: 0, y: 0, width: 1_000, height: 120)
    )
    let tiny = ScreenWindow(
        windowID: 7,
        processID: 12,
        title: "Preview",
        frame: CGRect(x: 300, y: 300, width: 40, height: 40)
    )
    let result = survey(
        [main, strip, tiny],
        candidates: [
            AXWindow(frame: front, title: "Docs - Google Chrome", url: "https://docs.example.com")
        ]
    )
    #expect(result.plan.clearedBrowserWindows == [5: "Docs"])
    #expect(result.plan.exceptedWindowIDs == [6, 7])
    #expect(result.plan.videoDoubts.isEmpty)
    #expect(result.audio.doubt == nil)
}

@Test func aWindowNotOnScreenIsLeftOutEvenWithARememberedAddress() {
    let memory = WindowRecords()
    var window = ScreenWindow(windowID: 8, processID: 12, title: "Docs", frame: front)
    _ = memory.recall(
        BrowserWindowReads(
            addresses: [8: "https://docs.example.com"],
            accessibilityTitles: [8: ["Docs - Google Chrome"]]
        ),
        windows: [window]
    )
    window.isOnScreen = false
    let recalled = memory.recall(BrowserWindowReads(), windows: [window])
    #expect(recalled.addresses[8] == "https://docs.example.com")
    let result = planned([window], reads: recalled)
    #expect(result.plan.exceptedWindowIDs == [8])
    #expect(result.plan.videoDoubts.isEmpty)
    #expect(result.audio.doubt == nil)
}

@Test func aRememberedPrivateWindowStaysPrivateOnAnotherSpace() {
    let memory = WindowRecords()
    var window = ScreenWindow(windowID: 9, processID: 12, title: "Plain page", frame: front)
    _ = memory.recall(
        BrowserWindowReads(
            addresses: [9: "http://plain.example.com/"],
            accessibilityTitles: [9: ["Plain page - Google Chrome (Incognito)"]]
        ),
        windows: [window]
    )
    window.isOnScreen = false
    let result = planned([window], reads: memory.recall(BrowserWindowReads(), windows: [window]))
    #expect(result.audio.doubt == .privateWindow(app: "Google Chrome"))
    #expect(result.plan.exceptedWindowIDs == [9])
}

@Test func anAddressReadWithoutAnAccessibilityTitleIsNotRemembered() {
    let memory = WindowRecords()
    var window = ScreenWindow(windowID: 10, processID: 12, title: "Plain page", frame: front)
    _ = memory.recall(
        BrowserWindowReads(addresses: [10: "http://plain.example.com/"]),
        windows: [window]
    )
    window.isOnScreen = false
    let result = planned([window], reads: memory.recall(BrowserWindowReads(), windows: [window]))
    #expect(memory.count == 0)
    #expect(result.audio.doubt == .unreadWindow(app: "Google Chrome"))
}

struct BrowserCase: Sendable, CustomTestStringConvertible {
    var app: ScreenApp
    var listTitle: String
    var accessibilityTitle: String
    var leftOut: Bool

    var testDescription: String { "\(app.bundleID): \(accessibilityTitle)" }
}

let browserCases = [
    BrowserCase(
        app: chrome,
        listTitle: "Quarterly plan",
        accessibilityTitle: "Quarterly plan - Google Chrome",
        leftOut: false
    ),
    BrowserCase(
        app: chrome,
        listTitle: "Quarterly plan",
        accessibilityTitle: "Quarterly plan - Google Chrome (Incognito)",
        leftOut: true
    ),
    BrowserCase(
        app: chrome,
        listTitle: "Quarterly plan",
        accessibilityTitle: "Quarterly plan - Google Chrome - Work",
        leftOut: false
    ),
    BrowserCase(
        app: chrome,
        listTitle: "Plan trimestral",
        accessibilityTitle: "Plan trimestral - Google Chrome (incógnito)",
        leftOut: true
    ),
    BrowserCase(
        app: ScreenApp(processID: 12, bundleID: "com.microsoft.edgemac", name: "Microsoft Edge"),
        listTitle: "Quarterly plan",
        accessibilityTitle: "Quarterly plan - InPrivate - Microsoft Edge",
        leftOut: true
    ),
    BrowserCase(
        app: ScreenApp(processID: 12, bundleID: "com.brave.Browser", name: "Brave Browser"),
        listTitle: "Quarterly plan",
        accessibilityTitle: "Quarterly plan - Brave (Private)",
        leftOut: true
    ),
    BrowserCase(
        app: ScreenApp(processID: 12, bundleID: "org.mozilla.firefox", name: "Firefox"),
        listTitle: "Quarterly plan — Mozilla Firefox Private Browsing",
        accessibilityTitle: "Quarterly plan — Mozilla Firefox Private Browsing",
        leftOut: true
    ),
    BrowserCase(
        app: ScreenApp(processID: 12, bundleID: "com.apple.Safari", name: "Safari"),
        listTitle: "Private Browsing",
        accessibilityTitle: "Private Browsing",
        leftOut: true
    ),
    BrowserCase(
        app: ScreenApp(processID: 12, bundleID: "com.apple.Safari", name: "Safari"),
        listTitle: "Quarterly plan",
        accessibilityTitle: "Quarterly plan",
        leftOut: false
    ),
    BrowserCase(
        app: ScreenApp(
            processID: 12,
            bundleID: "org.torproject.torbrowser",
            name: "Tor Browser"
        ),
        listTitle: "Quarterly plan — Tor Browser",
        accessibilityTitle: "Quarterly plan — Tor Browser",
        leftOut: true
    ),
]

@Test(arguments: browserCases)
func eachBrowsersPrivateTitleKeepsItsWindowOutOfTheVideo(_ item: BrowserCase) {
    let window = ScreenWindow(windowID: 11, processID: 12, title: item.listTitle, frame: corner)
    let result = survey(
        [window],
        apps: [item.app],
        candidates: [
            AXWindow(
                frame: corner,
                title: item.accessibilityTitle,
                url: "https://plan.example.com"
            )
        ]
    )
    #expect(result.plan.exceptedWindowIDs.contains(11) == item.leftOut)
    #expect(result.plan.clearedBrowserWindows.keys.contains(11) == !item.leftOut)
    let doubt: AudioDoubt? = item.leftOut ? .privateWindow(app: item.app.name) : nil
    #expect(result.audio.doubt == doubt)
}

@Test func theStatusNoteNamesTheAppAndKindButNoTitleOrAddress() {
    let incognito = ScreenWindow(windowID: 12, processID: 12, title: "Plain page", frame: corner)
    let bank = ScreenWindow(windowID: 13, processID: 12, title: "Sign in", frame: front)
    let result = survey(
        [incognito, bank],
        candidates: [
            AXWindow(
                frame: corner,
                title: "Plain page - Google Chrome (Incognito)",
                url: "http://plain.example.com/"
            ),
            AXWindow(frame: front, title: "Sign in - Google Chrome", url: "https://www.chase.com/"),
        ]
    )
    let note = result.plan.leftOutNote
    #expect(
        note == "leaving out of the video a private window in Google Chrome"
            + " and a blocked site in Google Chrome"
    )
    #expect(note?.contains("Plain") == false && note?.contains("chase") == false)

    let untrusted = planned(
        [incognito],
        reads: BrowserWindowReads(unreadable: [12], trusted: false)
    )
    #expect(
        untrusted.plan.leftOutNote
            == "leaving out of the video every browser window (Accessibility is not granted)"
    )
    #expect(planned([], reads: BrowserWindowReads()).plan.leftOutNote == nil)
}

@Test func theVisualRecordStatusLineCarriesTheSourcesNote() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let clock = Clock()
    let ledger = FrameLedger(now: { clock.now }, write: { _ in })
    let frames = FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) },
        makeEncoder: makeHEVCEncoder,
        ledger: ledger,
        displaysAwake: { clock.isAwake }
    )
    try await frames.start()
    #expect(await frames.statusLine() == "recording, 0 frames kept, 0 segments saved")
    await source.setLeftOutNote("leaving out of the video a private window in Google Chrome")
    #expect(
        await frames.statusLine()
            == "recording, 0 frames kept, 0 segments saved,"
            + " leaving out of the video a private window in Google Chrome"
    )
    clock.advance(20)
    #expect(
        await frames.statusLine()
            == "no frames from macOS for 20 s, 0 frames kept, 0 segments saved,"
            + " leaving out of the video a private window in Google Chrome"
    )
    await frames.stop()
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = ContinuousClock.now
    private var awake = true

    var now: ContinuousClock.Instant { lock.withLock { time } }
    var isAwake: Bool { lock.withLock { awake } }

    func advance(_ seconds: Int) {
        lock.withLock { time += .seconds(seconds) }
    }

    func sleep() {
        lock.withLock { awake = false }
    }
}

@Test func theStatusSaysWhenMacOSSentNoFramesForTwentySecondsWithADisplayAwake() async throws {
    let test = try VisualTestFolder()
    let clock = Clock()
    let ledger = FrameLedger(now: { clock.now }, write: { _ in })
    let frames = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) },
        makeEncoder: makeHEVCEncoder,
        ledger: ledger,
        displaysAwake: { clock.isAwake }
    )
    try await frames.start()
    clock.advance(19)
    #expect(await frames.statusLine() == "recording, 0 frames kept, 0 segments saved")
    clock.advance(26)
    #expect(
        await frames.statusLine()
            == "no frames from macOS for 40 s, 0 frames kept, 0 segments saved"
    )
    var lines: Set<String> = []
    for _ in 0..<3_600 {
        clock.advance(1)
        lines.insert(await frames.statusLine())
    }
    #expect(lines.count == 61)
    #expect(
        await frames.statusLine()
            == "no frames from macOS for 60 min, 0 frames kept, 0 segments saved"
    )
    ledger.received()
    clock.advance(5)
    #expect(await frames.statusLine().hasPrefix("recording,"))
    clock.advance(30)
    clock.sleep()
    #expect(await frames.statusLine().hasPrefix("recording,"))
    await frames.stop()
}

@Test func aPlanTightensOnlyWhenItLeavesOutAWindowItDidNotBefore() {
    var old = CaptureFilterPlan(includedProcessIDs: [10, 12], exceptedWindowIDs: [2])
    old.clearedBrowserWindows = [1: "Docs"]
    var renamed = old
    renamed.clearedBrowserWindows = [1: "Docs 2"]
    #expect(!renamed.tightens(from: old))
    var newlyCleared = old
    newlyCleared.clearedBrowserWindows[3] = "Mail"
    #expect(!newlyCleared.tightens(from: old))
    var hidden = old
    hidden.exceptedWindowIDs.insert(1)
    #expect(hidden.tightens(from: old))
}
