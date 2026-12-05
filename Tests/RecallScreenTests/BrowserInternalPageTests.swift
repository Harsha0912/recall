import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

private struct PageWindow: WindowAddressSource {
    var frame: CGRect?
    var title: String?
    var node: FakeNode
    var reader = BrowserURLReader()
    func address() -> String? { reader.url(in: node) }
    func page() -> BrowserPage { reader.page(in: node) }
}

private let chrome = ScreenApp(processID: 30, bundleID: "com.google.Chrome", name: "Google Chrome")
private let frame = CGRect(x: 40, y: 40, width: 900, height: 700)

private func barWindow(
    _ text: String?,
    placeholder: String? = nil,
    pages: [FakeNode] = []
) -> FakeNode {
    let bar = FakeNode(
        role: "AXTextField",
        value: text,
        label: "Address and search bar",
        placeholder: placeholder
    )
    return FakeNode(role: "AXWindow", children: [.group([bar])] + pages)
}

private var exclusions: ExclusionList {
    var list = ExclusionList.defaults
    list.hosts.append("bank.example.com")
    return list
}

private func survey(
    _ nodes: [(title: String, node: FakeNode)],
    reader: BrowserURLReader = BrowserURLReader()
) -> (reads: BrowserWindowReads, privacy: AudioPrivacy) {
    let windows = nodes.enumerated().map { index, entry in
        ScreenWindow(
            windowID: UInt32(index + 1),
            processID: chrome.processID,
            title: entry.title,
            frame: frame.offsetBy(dx: CGFloat(index) * 200, dy: 0)
        )
    }
    let candidates = nodes.enumerated().map { index, entry in
        PageWindow(
            frame: windows[index].frame,
            title: entry.title,
            node: entry.node,
            reader: reader
        )
    }
    let reads = BrowserWindowAddresses.reads(
        windows: windows,
        inTime: { true },
        candidates: { _ in candidates }
    )
    let privacy = AudioPrivacySurvey.privacy(
        apps: [chrome],
        windows: windows,
        reads: reads,
        exclusions: exclusions
    )
    return (reads, privacy)
}

@Test(arguments: [
    "chrome://settings/",
    "about:preferences",
    "edge://settings",
    "brave://settings",
    "vivaldi://settings",
    "opera://settings",
    "arc://downloads",
    "devtools://devtools/bundled/inspector.html",
    "chrome-search://local-ntp/local-ntp.html",
    "chrome-untrusted://print/",
    "CHROME://history",
    "view-source:chrome://settings/",
    "",
])
func anInternalPageInANormalWindowDoesNotSilence(text: String) {
    let result = survey([("Settings", barWindow(text))])
    #expect(result.privacy.doubt == nil)
    #expect(result.reads.addresses.isEmpty)
    #expect(result.reads.internalPages == [1])
    #expect(BrowserURLReader().url(in: barWindow(text)) == nil)
}

@Test func aNewTabShowingOnlyItsPlaceholderDoesNotSilence() {
    let placeholder = "Search Example or type a URL"
    let newTab = barWindow(placeholder, placeholder: placeholder)
    #expect(survey([("New Tab", newTab)]).privacy.doubt == nil)
    #expect(BrowserURLReader().url(in: newTab) == nil)
    let typed = barWindow("not the placeholder", placeholder: placeholder)
    #expect(survey([("New Tab", typed)]).privacy.doubt == .unreadWindow(app: "Google Chrome"))
}

@Test func anInternalPageInAPrivateWindowStillSilences() {
    let result = survey([("New Incognito Tab", barWindow(""))])
    #expect(result.privacy.doubt == .privateWindow(app: "Google Chrome"))
    let settings = survey([("Settings - Incognito", barWindow("chrome://settings"))])
    #expect(settings.privacy.doubt == .privateWindow(app: "Google Chrome"))
}

@Test func anAddressBarThatCouldNotBeFoundOrReadStillSilences() {
    let noBar = FakeNode(role: "AXWindow", children: [.text("New Tab")])
    let wrongLabel = FakeNode(
        role: "AXWindow",
        children: [FakeNode(role: "AXTextField", value: "", label: "Find in page")]
    )
    for node in [noBar, wrongLabel, barWindow(nil)] {
        #expect(survey([("New Tab", node)]).privacy.doubt == .unreadWindow(app: "Google Chrome"))
    }
}

@Test func anEmptyBarIsNotInternalWhenThePageCouldNotBeWalkedOrIsNotInternal() {
    var short = BrowserURLReader()
    short.maxNodes = 3
    let bar = FakeNode(role: "AXTextField", value: "", label: "Address and search bar")
    let filler = (0..<5).map { _ in FakeNode(role: "AXGroup") }
    let longWindow = FakeNode(role: "AXWindow", children: [bar] + filler)
    #expect(survey([("New Tab", longWindow)]).privacy.doubt == nil)
    #expect(
        survey([("New Tab", longWindow)], reader: short).privacy.doubt
            == .unreadWindow(app: "Google Chrome")
    )
    let extensionTab = barWindow(
        "",
        pages: [FakeNode(role: "AXWebArea", url: "chrome-extension://abcdef/newtab.html")]
    )
    let unnamedPage = barWindow("", pages: [FakeNode(role: "AXWebArea")])
    for node in [extensionTab, unnamedPage] {
        #expect(survey([("New Tab", node)]).privacy.doubt == .unreadWindow(app: "Google Chrome"))
    }
    let internalPage = barWindow(
        "",
        pages: [FakeNode(role: "AXWebArea", url: "chrome://new-tab-page/")]
    )
    #expect(survey([("New Tab", internalPage)]).privacy.doubt == nil)
}

@Test func anEmptyBarOverABlockedPageIsJudgedByThePage() {
    let editing = barWindow(
        "",
        pages: [FakeNode(role: "AXWebArea", url: "https://bank.example.com/home")]
    )
    #expect(survey([("Account", editing)]).privacy.doubt == .blockedSite(app: "Google Chrome"))
}

@Test func viewSourceIsJudgedByItsTarget() {
    let blocked = survey([("Source", barWindow("view-source:https://bank.example.com/home"))])
    #expect(blocked.privacy.doubt == .blockedSite(app: "Google Chrome"))
    #expect(blocked.reads.addresses.isEmpty)
    let bareBlocked = survey([("Source", barWindow("view-source:bank.example.com/home"))])
    #expect(bareBlocked.privacy.doubt == .blockedSite(app: "Google Chrome"))
    let allowed = survey([("Source", barWindow("view-source:https://docs.example.com/"))])
    #expect(allowed.privacy.doubt == nil)
    #expect(allowed.reads.addresses.isEmpty)
    let unknown = survey([("Source", barWindow("view-source:file:///Users/me/a.html"))])
    #expect(unknown.privacy.doubt == .unreadWindow(app: "Google Chrome"))
    #expect(BrowserURLReader().url(in: barWindow("view-source:https://docs.example.com/")) == nil)
}

@Test(arguments: [
    "chrome-extension://abcdef/options.html",
    "file:///Users/me/notes.html",
    "javascript:void(0)",
    "data:text/html,hello",
])
func extensionAndFilePagesStillSilence(text: String) {
    let result = survey([("Page", barWindow(text))])
    #expect(result.privacy.doubt == .unreadWindow(app: "Google Chrome"))
    #expect(result.reads.internalPages.isEmpty)
}

@Test func theReasonForRealDoubtIsUnchangedBesideAnInternalPage() {
    let noBar = FakeNode(role: "AXWindow", children: [.text("Docs")])
    let result = survey([("Settings", barWindow("chrome://settings")), ("Docs", noBar)])
    #expect(result.privacy.doubt?.reason == "a Google Chrome window that could not be read")
}

@Test func theVideoStillLeavesAnInternalPageWindowOut() {
    let result = survey([("Settings", barWindow("chrome://settings"))])
    let window = ScreenWindow(windowID: 1, processID: chrome.processID, title: "Settings")
    let plan = CaptureFilterPlan.make(
        apps: [chrome],
        windows: [window],
        exclusions: exclusions,
        ownProcessID: 1,
        browserURLs: result.reads.addresses
    )
    #expect(plan.exceptedWindowIDs == [1])
}
