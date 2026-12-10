// Target: RecallScreenTests
import Testing

@testable import RecallScreen

/// isBrowser's doc: "Web apps made by a browser count as that browser."
/// Chromium-based browsers name installed-site shims "<browser ID>.app.<app id>".
struct InterrogateBrowserWebAppTests {
    @Test(arguments: [
        "com.microsoft.edgemac.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
        "com.brave.Browser.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
        "com.google.Chrome.beta.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
        "org.chromium.Chromium.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
    ])
    func chromiumWebAppsOfOtherBrowsersCountAsBrowsers(bundleID: String) {
        #expect(BrowserURLReader.isBrowser(bundleID: bundleID))
    }
}
