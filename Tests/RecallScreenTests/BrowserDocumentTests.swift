import ApplicationServices
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private let askedBrowsers = [
    "com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser",
]

private let address = "http://127.0.0.1:8123/board"

private func page(
    bundle: String = "com.google.Chrome",
    title: String = "Board",
    browser: Bool = true
) -> ScreenSnapshot {
    ScreenSnapshot(
        appName: "Browser",
        bundleID: bundle,
        windowTitle: title,
        text: "",
        capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
        isBrowser: browser,
        window: WindowPlace(
            processID: 42,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            title: title
        )
    )
}

private func source() -> AccessibilityReader {
    let instant = ContinuousClock.now
    var urlReader = BrowserURLReader()
    urlReader.now = { instant }
    return AccessibilityReader(
        exclusions: ExclusionList(
            bundleIDs: [],
            hosts: ["blocked.example"],
            privateWindowMarkers: ["Private Browsing"]
        ),
        walker: TextWalker(limits: .standard, now: { instant }),
        urlReader: urlReader,
        textReuse: IdleTextReuse(secondsSinceInput: { 0 })
    )
}

@Test(arguments: askedBrowsers, [(true, true), (true, false), (false, true), (false, false)])
func interfaceRequestsDocumentThenReadsVerifiedBody(browser: String, shown: (Bool, Bool)) {
    let (hasDocument, fullAddress) = shown
    let reader = source()
    var requests = 0
    let barValue = fullAddress ? address : String(address.dropFirst(7))
    let field = FakeNode(role: "AXTextField", value: barValue, label: "Address and search bar")
    let bar = FakeNode(role: "AXToolbar", children: [field])
    let initial = FakeNode(role: "AXWindow", document: hasDocument ? address : nil, children: [bar])
    for _ in 0..<10 {
        let result = reader.readContent(in: initial, snapshot: page(bundle: browser)) {
            requests += 1
            return .success
        }
        let expected = hasDocument || fullAddress ? address : "https://" + barValue
        #expect(result.url == expected)
        #expect(result.pixelText == .blocked)
    }
    #expect(requests == 1)
    let hidden = FakeNode.text("Hidden contents")
    let denied = FakeNode(role: "AXWebArea", url: "https://blocked.example/", children: [hidden])
    let changed = FakeNode(role: "AXWindow", children: [bar, .group([denied])])
    let excluded = reader.readContent(in: changed, snapshot: page(bundle: browser)) {
        requests += 1
        return .success
    }
    #expect(excluded.text.isEmpty)
    #expect(excluded.pixelText == .blocked)
    #expect(!hidden.valueWasRead)
    let body = FakeNode.text("Orchard inventory")
    let area = FakeNode(role: "AXWebArea", url: address, children: [body])
    let loaded = FakeNode(role: "AXWindow", children: [bar, .group([area])])
    let result = reader.readContent(in: loaded, snapshot: page(bundle: browser)) {
        requests += 1
        return .success
    }
    #expect(requests == 1)
    #expect(result.text.contains("Orchard inventory"))
    #expect(result.pixelText == .blocked)
    #expect(body.roleReads == 1)
}

@Test(arguments: askedBrowsers)
func discoverySkipsExcludedProtectedAndUncertainWindows(browser: String) {
    let reader = source()
    let field = FakeNode(role: "AXSecureTextField", value: "Synthetic hidden field")
    let blocked = FakeNode.text("Hidden board")
    let excluded = FakeNode(
        role: "AXWindow",
        document: "https://blocked.example/",
        children: [blocked]
    )
    let nodes = [
        excluded,
        FakeNode(role: "AXWindow"),
        FakeNode(role: "AXWindow", document: address, children: [field]),
        FakeNode(role: "AXWindow", document: address, childrenFail: true),
        FakeNode(
            role: "AXWindow",
            document: address,
            children: [
                FakeNode(role: "AXWebArea", url: "https://blocked.example/", children: [blocked])
            ]
        ),
        FakeNode(
            role: "AXWindow",
            document: address,
            children: [FakeNode(role: "AXWebArea", url: address, children: [.text("Body")])]
        ),
    ]
    for node in nodes {
        let result = reader.readContent(in: node, snapshot: page(bundle: browser)) {
            Issue.record("Unexpected document request")
            return .success
        }
        #expect(result.pixelText == .blocked)
    }
    #expect(!field.valueWasRead)
    #expect(!blocked.valueWasRead)
    let window = FakeNode(role: "AXWindow", document: address)
    for snapshot in [
        page(bundle: browser, title: "Board — Private Browsing"),
        page(bundle: "com.apple.Safari"), page(bundle: "com.vivaldi.Vivaldi"),
        page(bundle: "com.example.editor", browser: false), page(bundle: browser, browser: false),
    ] {
        _ = reader.readContent(in: window, snapshot: snapshot) {
            Issue.record("Unexpected document request")
            return .success
        }
    }
    var limited = source()
    limited.walker.limits.maxNodes = 0
    _ = limited.readContent(in: window, snapshot: page(bundle: browser)) {
        Issue.record("Unexpected document request")
        return .success
    }
}

@Test func documentRequestsRespectActivationDelayPerProcess() {
    let requests = BrowserDocumentRequests()
    let start = ContinuousClock.now
    let launch = Date(timeIntervalSince1970: 1_700_000_000)
    func attempt(_ pid: Int32, _ date: Date?, _ seconds: Int, _ result: AXError) -> Bool {
        requests.request(for: pid, launched: date, at: start + .seconds(seconds)) { result }
    }
    #expect(attempt(42, launch, 0, .success))
    #expect(!attempt(42, launch, 600, .success))
    #expect(!attempt(42, nil, 601, .success))
    #expect(attempt(42, launch.addingTimeInterval(602), 602, .success))
    #expect(!attempt(42, launch, 603, .success))
    #expect(attempt(43, nil, 0, .attributeUnsupported))
    #expect(!attempt(43, nil, 600, .success))
    #expect(attempt(44, launch, 0, .invalidUIElement))
    #expect(!attempt(44, launch, 59, .invalidUIElement))
    #expect(attempt(44, launch, 60, .invalidUIElement))
    #expect(!attempt(44, launch, 120, .invalidUIElement))
}

@Test func documentConcurrentRequestsAdmitOnlyOne() async {
    let requests = BrowserDocumentRequests()
    let admitted = await withTaskGroup(of: Bool.self) { group in
        for _ in 0..<32 {
            group.addTask {
                requests.request(for: 42, launched: nil) { .success }
            }
        }
        var count = 0
        for await result in group where result { count += 1 }
        return count
    }
    #expect(admitted == 1)
}

@Test(arguments: askedBrowsers)
func discoveryRejectsCredentialBearingDocument(browser: String) {
    let reader = source()
    var attempts = 0
    for userInfo in ["fixture", "fixture:synthetic"] {
        let node = FakeNode(role: "AXWindow", document: "https://\(userInfo)@garden.example/board")
        let result = reader.readContent(in: node, snapshot: page(bundle: browser)) {
            attempts += 1
            return .success
        }
        #expect(result.pixelText == .blocked)
    }
    #expect(attempts == 0)
    _ = reader.readContent(
        in: FakeNode(role: "AXWindow", document: address),
        snapshot: page(bundle: browser)
    ) {
        attempts += 1
        return .success
    }
    #expect(attempts == 1)
}
