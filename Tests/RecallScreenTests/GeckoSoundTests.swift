import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

struct GeckoSoundTests {
    static let frame = CGRect(x: 0, y: 0, width: 1_000, height: 700)
    static let title = "Garden plan"
    static let marked = "Garden plan — Private Browsing"

    struct Listed: WindowAddressSource {
        var node: FakeNode
        var reader: BrowserURLReader
        var frame: CGRect? { GeckoSoundTests.frame }
        var title: String? { node.title }
        func address() -> String? { reader.url(in: node) }
        func page() -> BrowserPage { reader.page(in: node) }
        func walk() -> PageWalk { reader.walk(in: node) }
    }

    static func doubts(title: String, address: String?, exclusions: ExclusionList = .defaults)
        -> [AudioDoubt]
    {
        let page = FakeNode(role: "AXWebArea", url: address)
        let node = FakeNode(
            role: "AXWindow",
            title: title,
            children: address == nil ? [] : [page]
        )
        node.isInGecko = true
        let window = ScreenWindow(windowID: 7, processID: 12, title: title, frame: frame)
        let app = ScreenApp(
            processID: 12,
            bundleID: "org.mozilla.firefox",
            name: "Firefox",
            kind: BrowserDetection().kind(processID: 12, bundleID: "org.mozilla.firefox")
        )
        let start = ContinuousClock.now
        var reader = AudioPrivacySurvey.addresses.urlReader
        reader.now = { start }
        let reads = BrowserWindowAddresses.reads(
            windows: [window],
            inTime: { true },
            candidates: { _ in [Listed(node: node, reader: reader)] }
        )
        return AudioPrivacySurvey.privacy(
            apps: [app],
            windows: [window],
            reads: reads,
            exclusions: exclusions
        ).doubts
    }

    @Test func aFirefoxThatSharesItsPageKeepsItsSound() {
        #expect(Self.doubts(title: Self.title, address: "https://garden.example/plan").isEmpty)
        #expect(Self.doubts(title: Self.title, address: "about:home").isEmpty)
    }

    @Test func aFirefoxThatSharesNothingStillHoldsTheSound() {
        #expect(Self.doubts(title: Self.title, address: nil) == [.unreadWindow(app: "Firefox")])
    }

    @Test(arguments: ["https://garden.example/plan", nil])
    func aMarkedPrivateWindowStillHoldsTheSound(address: String?) {
        #expect(
            Self.doubts(title: Self.marked, address: address) == [.privateWindow(app: "Firefox")]
        )
    }

    @Test func aBlockedSiteInFirefoxStillHoldsTheSound() {
        var exclusions = ExclusionList.defaults
        exclusions.hosts.append("garden.example")
        #expect(
            Self.doubts(
                title: Self.title,
                address: "https://garden.example/plan",
                exclusions: exclusions
            ) == [.blockedSite(app: "Firefox")]
        )
    }

    @Test func aFirefoxNamedAsNoBrowserIsJudgedAsBeforeForSound() {
        let detection = BrowserDetection(neverBrowserBundleIDs: ["org.mozilla.firefox"])
        #expect(detection.kind(processID: 12, bundleID: "org.mozilla.firefox") == .other)
        #expect(detection.screenKind(processID: 12, bundleID: "org.mozilla.firefox") == .browser)
    }
}
