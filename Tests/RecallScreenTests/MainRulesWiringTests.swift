import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

private struct ReaderBackedWindow: WindowAddressSource {
    var frame: CGRect?
    var title: String?
    var node: FakeNode
    func address() -> String? { BrowserURLReader().url(in: node) }
    func page() -> BrowserPage { BrowserURLReader().page(in: node) }
}

private func addressBarWindow(_ text: String) -> FakeNode {
    let bar = FakeNode(role: "AXTextField", value: text, label: "Address and search bar")
    return FakeNode(role: "AXWindow", children: [.group([bar])])
}

private func surveyed(
    app: ScreenApp,
    window: ScreenWindow,
    urls: [UInt32: String] = [:]
) -> AudioPrivacy {
    AudioPrivacySurvey.privacy(
        apps: [app],
        windows: [window],
        reads: BrowserWindowReads(addresses: urls),
        exclusions: .defaults
    )
}

@Test func aLocalizedPrivateTitleSilencesTheBrowserInTheAudioSurvey() {
    let brave = ScreenApp(processID: 20, bundleID: "com.brave.Browser", name: "Brave Browser")
    let window = ScreenWindow(windowID: 1, processID: 20, title: "Neuer Tab (Privat)")
    let privacy = surveyed(app: brave, window: window, urls: [1: "https://example.com"])
    #expect(privacy.doubt == .privateWindow(app: "Brave Browser"))
}

@Test func aLocalizedPrivateTitleIsLeftOutOfTheVisualRecord() {
    let chrome = ScreenApp(processID: 21, bundleID: "com.google.Chrome")
    let window = ScreenWindow(windowID: 2, processID: 21, title: "Nueva pestaña (incógnito)")
    let plan = CaptureFilterPlan.make(
        apps: [chrome],
        windows: [window],
        exclusions: .defaults,
        ownProcessID: 1,
        browserReads: BrowserWindowReads(addresses: [2: "https://example.com"])
    )
    #expect(plan.exceptedWindowIDs == [2])
}

@Test func aBetaBrowserWindowThatWasNotReadSilencesSystemAudio() {
    let beta = ScreenApp(processID: 22, bundleID: "com.google.Chrome.beta", name: "Chrome Beta")
    let window = ScreenWindow(windowID: 3, processID: 22, title: "Docs")
    #expect(surveyed(app: beta, window: window).doubt == .unreadWindow(app: "Chrome Beta"))
}

@Test func aSafariWebAppCountsAsABrowserForTheVisualRecord() {
    let webApp = ScreenApp(processID: 23, bundleID: "com.apple.Safari.WebApp.ABC123")
    let window = ScreenWindow(windowID: 4, processID: 23, title: "Bank")
    let plan = CaptureFilterPlan.make(
        apps: [webApp],
        windows: [window],
        exclusions: .defaults,
        ownProcessID: 1
    )
    #expect(plan.browserProcessIDs == [23])
    #expect(plan.exceptedWindowIDs == [4])
}

@Test func aPasswordManagerVaultSilencesSystemAudioAndLeavesTheVisualRecord() {
    let chrome = ScreenApp(processID: 24, bundleID: "com.google.Chrome", name: "Google Chrome")
    let window = ScreenWindow(windowID: 5, processID: 24, title: "Vault")
    let vault = [UInt32(5): "https://my.1password.com/vaults"]
    let privacy = surveyed(app: chrome, window: window, urls: vault)
    #expect(privacy.doubt == .blockedSite(app: "Google Chrome"))
    let plan = CaptureFilterPlan.make(
        apps: [chrome],
        windows: [window],
        exclusions: .defaults,
        ownProcessID: 1,
        browserReads: BrowserWindowReads(addresses: vault)
    )
    #expect(plan.exceptedWindowIDs == [5])
}

@Test func aNewPasswordManagerAppIsLeftOutOfTheVisualRecord() {
    let strongbox = ScreenApp(processID: 25, bundleID: "com.markmcguill.strongbox.mac")
    let plan = CaptureFilterPlan.make(
        apps: [strongbox],
        windows: [ScreenWindow(windowID: 6, processID: 25, title: "Strongbox")],
        exclusions: .defaults,
        ownProcessID: 1
    )
    #expect(plan.includedProcessIDs.isEmpty)
}

@Test func aBrowserSettingsPageInTheAddressBarIsAnInternalPageWithNoAddress() {
    let frame = CGRect(x: 10, y: 10, width: 800, height: 600)
    let window = ScreenWindow(windowID: 7, processID: 26, title: "Passwords", frame: frame)
    let candidate = ReaderBackedWindow(
        frame: frame,
        title: "Passwords",
        node: addressBarWindow("chrome://password-manager")
    )
    #expect(BrowserWindowAddresses.reading(of: window, among: [candidate]) == .internalPage)
    let allowed = ReaderBackedWindow(
        frame: frame,
        title: "Passwords",
        node: addressBarWindow("example.com/docs")
    )
    #expect(
        BrowserWindowAddresses.reading(of: window, among: [allowed])
            == .address("https://example.com/docs")
    )
}
