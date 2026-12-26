import ApplicationServices
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

struct GeckoBrowserTests {
    static let address = "https://garden.example/plan"
    static let frame = CGRect(x: 0, y: 0, width: 1_000, height: 700)
    static let titles = [
        "Garden plan", "Garden plan — Private Browsing", "Garden plan — Privater Modus", "",
    ]

    struct Listed: WindowAddressSource {
        var node: FakeNode
        var reader = GeckoBrowserTests.reader
        var frame: CGRect? { GeckoBrowserTests.frame }
        var title: String? { node.title }
        func address() -> String? { reader.url(in: node) }
        func page() -> BrowserPage { reader.page(in: node) }
        func walk() -> PageWalk { reader.walk(in: node) }
    }

    static func window(title: String, gecko: Bool, shares: Bool = true) -> FakeNode {
        let page = FakeNode(role: "AXWebArea", url: address, children: [.text("Garden notes")])
        let node = FakeNode(role: "AXWindow", title: title, children: shares ? [page] : [])
        node.isInGecko = gecko
        return node
    }

    static var reader: BrowserURLReader {
        let start = ContinuousClock.now
        var reader = BrowserURLReader()
        reader.now = { start }
        return reader
    }

    static func read(_ window: FakeNode, bundleID: String) -> ScreenSnapshot {
        let start = ContinuousClock.now
        let title = window.title ?? ""
        var snapshot = ScreenSnapshot(
            appName: "Browser",
            bundleID: bundleID,
            windowTitle: title,
            text: "",
            capturedAt: Date(),
            window: WindowPlace(processID: 12, frame: frame, title: title)
        )
        snapshot.isBrowser = true
        return AccessibilityReader(
            walker: TextWalker(limits: .standard, now: { start }),
            urlReader: reader,
            textReuse: IdleTextReuse(secondsSinceInput: { 0 })
        )
        .readContent(in: window, snapshot: snapshot)
    }

    static func staysOut(_ snapshot: ScreenSnapshot) -> Bool {
        ScreenPrivacy.reason(
            bundleID: snapshot.bundleID,
            windowTitle: snapshot.windowTitle,
            url: snapshot.url,
            exclusions: .defaults,
            isBrowser: snapshot.isBrowser
        ) != nil
    }

    static func plan(
        _ window: FakeNode,
        bundleID: String,
        unreadAddress: UnreadAddressPolicy = .leaveOut
    ) -> CaptureFilterPlan {
        let shown = ScreenWindow(
            windowID: 7,
            processID: 12,
            title: window.title ?? "",
            frame: frame
        )
        let reads = WindowRecords().browserReads(
            windows: [shown],
            browserPIDs: [12],
            inTime: { true },
            candidates: { _ in [Listed(node: window)] }
        )
        return CaptureFilterPlan.make(
            apps: [ScreenApp(processID: 12, bundleID: bundleID, name: "Browser", kind: .browser)],
            windows: [shown],
            exclusions: .defaults,
            ownProcessID: 1,
            browserReads: reads,
            unreadAddress: unreadAddress
        )
    }

    @Test(arguments: titles, [true, false])
    func nothingOfAGeckoWindowIsRead(title: String, shares: Bool) {
        for bundleID in ["org.mozilla.firefox", "com.example.lizard"] {
            let window = Self.window(title: title, gecko: true, shares: shares)
            let read = Self.read(window, bundleID: bundleID)
            #expect(read.text.isEmpty)
            #expect(read.url == nil)
            #expect(Self.staysOut(read))
            #expect(Self.reader.url(in: window) == nil)
        }
    }

    @Test(arguments: titles, [UnreadAddressPolicy.leaveOut, .keepLocalOnly])
    func aGeckoWindowIsLeftOutOfTheVideo(title: String, policy: UnreadAddressPolicy) {
        for shares in [true, false] {
            let plan = Self.plan(
                Self.window(title: title, gecko: true, shares: shares),
                bundleID: "org.mozilla.firefox",
                unreadAddress: policy
            )
            #expect(plan.exceptedWindowIDs == [7])
            #expect(plan.clearedBrowserWindows.isEmpty)
            #expect(plan.localOnlyBrowserWindows.isEmpty)
        }
    }

    @Test(arguments: ["com.apple.Safari", "com.google.Chrome"])
    func otherBrowsersAreReadAsBefore(bundleID: String) {
        let window = Self.window(title: "Garden plan", gecko: false)
        let read = Self.read(window, bundleID: bundleID)
        #expect(read.text.contains("Garden notes"))
        #expect(read.url == Self.address)
        #expect(!Self.staysOut(read))
        let plan = Self.plan(window, bundleID: bundleID)
        #expect(plan.clearedBrowserWindows == [7: "Garden plan"])
        #expect(plan.exceptedWindowIDs.isEmpty)
        let unread = Self.window(title: "Garden plan", gecko: false, shares: false)
        let kept = Self.plan(unread, bundleID: bundleID, unreadAddress: .keepLocalOnly)
        #expect(kept.localOnlyBrowserWindows == [7: "Garden plan"])
    }

    @Test(arguments: [UnreadAddressPolicy.leaveOut, .keepLocalOnly])
    func aGeckoWindowInFrontHoldsThePicture(policy: UnreadAddressPolicy) {
        let front = OnScreenWindow(
            windowID: 7,
            processID: 12,
            title: "Garden plan",
            frame: Self.frame
        )
        func verdict(_ page: BrowserPage?) -> FrontWindowVerdict {
            FrontWindowJudge.verdict(
                windows: [front],
                ownProcessID: 1,
                filter: nil,
                exclusions: .defaults,
                unreadAddress: policy,
                app: { _ in
                    FrontApp(
                        processID: 12,
                        bundleID: "org.mozilla.firefox",
                        name: "Firefox",
                        isBrowser: true
                    )
                },
                read: { _, _ in FrontWindowRead(title: "Garden plan", page: page) }
            )
        }
        let window = Self.window(title: "Garden plan", gecko: true)
        let blocked = FrontWindowVerdict.excluded(
            FrontWindowBlock(reason: .browserURLUnavailable, app: "Firefox")
        )
        #expect(verdict(Self.reader.walk(in: window).keptPage) == blocked)
        #expect(verdict(.address(Self.address)) == .eligible)
    }

    struct FakeApp {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "recall-gecko-\(UUID().uuidString)")
        var app: URL { folder.appending(path: "Lizard.app") }
        var program: URL { app.appending(path: "Contents/MacOS/lizard") }
        init(engine: Bool, extra: String? = nil) throws {
            let programs = app.appending(path: "Contents/MacOS")
            try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
            try Data().write(to: program)
            if engine { try Data().write(to: programs.appending(path: "XUL")) }
            if let extra {
                try FileManager.default.createDirectory(
                    at: app.appending(path: extra),
                    withIntermediateDirectories: true
                )
            }
        }
        func remove() { try? FileManager.default.removeItem(at: folder) }
    }

    static func answer(
        _ bundleID: String?,
        program: URL?,
        bundle: URL? = nil,
        processes: GeckoProcesses = GeckoProcesses(),
        started: UInt64? = 1
    ) -> Bool? {
        GeckoBrowser.answer(
            for: 12,
            bundleID: bundleID,
            bundle: bundle,
            processes: processes,
            started: { _ in started },
            executable: { _ in program }
        )
    }

    @Test func aGeckoBrowserIsKnownByItsIDOrItsEngine() throws {
        let plain = try FakeApp(engine: false)
        let lizard = try FakeApp(engine: true)
        defer { [plain, lizard].forEach { $0.remove() } }
        #expect(Self.answer("ORG.MOZILLA.FIREFOX", program: plain.program) == true)
        #expect(Self.answer("org.mozilla.firefox", program: nil) == true)
        for id in ["com.example.lizard", nil] {
            #expect(Self.answer(id, program: plain.program, bundle: plain.app) == false)
            #expect(Self.answer(id, program: lizard.program) == true)
            #expect(Self.answer(id, program: nil, bundle: lizard.app) == true)
            #expect(Self.answer(id, program: plain.program, bundle: lizard.app) == true)
            #expect(Self.answer(id, program: nil) == nil)
        }
    }

    @Test func anAnswerLastsUntilTheAppEnds() throws {
        let lizard = try FakeApp(engine: true)
        let plain = try FakeApp(engine: false)
        defer { [plain, lizard].forEach { $0.remove() } }
        let processes = GeckoProcesses()
        let id = "com.example.lizard"
        #expect(Self.answer(id, program: lizard.program, processes: processes) == true)
        lizard.remove()
        #expect(Self.answer(id, program: nil, processes: processes) == true)
        #expect(Self.answer(id, program: lizard.program, processes: processes) == true)
        #expect(
            Self.answer(id, program: plain.program, processes: processes, started: 2) == false
        )
        #expect(Self.answer(id, program: nil, processes: GeckoProcesses()) == nil)
    }

    @Test func aBrowserThatCannotBeLookedUpIsReadOnlyIfItIsKnown() {
        #expect(!GeckoBrowser.mayBeGecko(bundleID: "com.apple.Safari"))
        #expect(!GeckoBrowser.mayBeGecko(bundleID: "com.google.Chrome"))
        #expect(!GeckoBrowser.mayBeGecko(bundleID: "com.google.Chrome.app.abcdef"))
        #expect(GeckoBrowser.mayBeGecko(bundleID: "com.example.lizard"))
        #expect(GeckoBrowser.mayBeGecko(bundleID: nil))
    }

    @Test func theEngineCountsWhenTheAppCannotBeFound() throws {
        let lizard = try FakeApp(engine: true)
        defer { lizard.remove() }
        let detection = BrowserDetection(
            neverBrowserBundleIDs: ["com.example.reader"],
            locate: { _ in nil },
            isGecko: { _, id in Self.answer(id, program: lizard.program) ?? false }
        )
        #expect(detection.kind(processID: 12, bundleID: "com.example.lizard") == .other)
        #expect(detection.screenKind(processID: 12, bundleID: "com.example.lizard") == .browser)
        #expect(detection.screenKind(processID: 12, bundleID: "com.example.reader") == .other)
        #expect(detection.screenKind(processID: 12, bundleID: "org.mozilla.thunderbird") == .other)
    }

    @Test(arguments: ["Contents/Resources/app", "Contents/Resources/app.asar"])
    func anAppThatOnlyUsesTheEngineIsStillRecorded(extra: String) throws {
        let reader = try FakeApp(engine: true, extra: extra)
        defer { reader.remove() }
        let detection = BrowserDetection(
            locate: { _ in reader.app },
            isGecko: { _, id in
                Self.answer(id, program: reader.program, bundle: reader.app) ?? false
            }
        )
        #expect(detection.kind(processID: 12, bundleID: "org.zotero.zotero") == .embedsChromium)
        #expect(
            detection.screenKind(processID: 12, bundleID: "org.zotero.zotero") == .embedsChromium
        )
    }

    @Test func aNoIsKeptOnlyIfTheProgramItselfWasFound() throws {
        let lizard = try FakeApp(engine: false)
        defer { lizard.remove() }
        let processes = GeckoProcesses()
        let id = "com.example.lizard"
        func ask(_ program: URL?) -> Bool? {
            Self.answer(id, program: program, bundle: lizard.app, processes: processes)
        }
        #expect(ask(nil) == false)
        try Data().write(to: lizard.app.appending(path: "Contents/MacOS/XUL"))
        #expect(ask(nil) == true)
    }

    @Test func appsWithoutTheEngineKeepTheirKind() {
        let detection = BrowserDetection()
        for id in ["com.apple.finder", "com.apple.Safari", "com.google.Chrome"] {
            let own = ProcessInfo.processInfo.processIdentifier
            #expect(
                detection.screenKind(processID: own, bundleID: id)
                    == detection.kind(processID: own, bundleID: id)
            )
        }
    }

    @Test func statusSaysWhyAGeckoBrowserStaysOut() throws {
        let lizard = try FakeApp(engine: true)
        defer { lizard.remove() }
        let lines = BrowserDetection().statusLines(applications: [
            ("com.example.lizard", "Lizard", lizard.app),
            ("one.ablaze.floorp", "Floorp", lizard.app),
        ])
        #expect(lines.count == 1)
        #expect(lines.first?.contains("built on Firefox") == true)
    }

    @Test func aRunningAppIsLookedUp() {
        let own = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        #expect(!AXElementNode(element: own).isInGecko)
        #expect(!GeckoBrowser.owns(processID: ProcessInfo.processInfo.processIdentifier))
    }

    @Test(arguments: GeckoBrowser.bundleIDs.sorted())
    func aListedGeckoBrowserStaysABrowserOnScreen(bundleID: String) {
        let detection = BrowserDetection(
            neverBrowserBundleIDs: [bundleID, "com.example.lizard"],
            locate: { _ in nil }
        )
        #expect(detection.screenKind(processID: 12, bundleID: bundleID) == .browser)
        #expect(detection.screenKind(processID: 12, bundleID: "com.example.lizard") == .other)
        #expect(detection.screenKind(processID: 12, bundleID: "org.mozilla.thunderbird") == .other)
    }
}
