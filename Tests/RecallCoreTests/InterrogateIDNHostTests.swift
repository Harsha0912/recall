// Target: RecallCoreTests
import Testing

@testable import RecallCore

struct InterrogateIDNHostTests {
    /// A user types the site as the address bar shows it; browsers report the
    /// page URL with the host in punycode.
    @Test func unicodeEntryBlocksPunycodeURL() {
        let list = ExclusionList(bundleIDs: [], hosts: ["bücher.de"], privateWindowMarkers: [])
        let reason = list.exclusionReason(
            bundleID: "com.google.Chrome",
            windowTitle: "Konto",
            url: "https://www.xn--bcher-kva.de/konto"
        )
        #expect(reason == .blockedHost("bücher.de"))
    }
}
