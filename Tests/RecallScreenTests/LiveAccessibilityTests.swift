import AppKit
import Foundation
import Testing

@testable import RecallScreen

/// Reads real windows on this Mac. Off by default, because CI has no
/// Accessibility permission and no apps open.
///
/// Run it by hand with:
/// `RECALL_LIVE_AX=1 swift test --filter LiveAccessibility`
/// It prints what it read, so look at the output with your own eyes.
private let isLiveRun = ProcessInfo.processInfo.environment["RECALL_LIVE_AX"] == "1"

@Suite(.enabled(if: isLiveRun))
struct LiveAccessibilityTests {
    @Test func readsFrontmostApp() throws {
        #expect(AccessibilityReader.isTrusted)
        let snapshot = try AccessibilityReader().snapshot()
        printSummary(snapshot)
        #expect(snapshot != nil)
    }

    @Test func readsEveryRunningBrowser() {
        let browsers = NSWorkspace.shared.runningApplications.filter { app in
            BrowserURLReader.isBrowser(bundleID: app.bundleIdentifier ?? "")
        }
        for browser in browsers {
            let start = ContinuousClock.now
            let snapshot = AccessibilityReader().snapshot(of: browser)
            print("took \(ContinuousClock.now - start)")
            printSummary(snapshot)
        }
    }

    private func printSummary(_ snapshot: ScreenSnapshot?) {
        guard let snapshot else {
            print("no snapshot")
            return
        }
        let lines = snapshot.text.split(separator: "\n")
        print("app: \(snapshot.appName) (\(snapshot.bundleID))")
        print("window: \(snapshot.windowTitle)")
        print("url: \(snapshot.url ?? "none")")
        print("text: \(lines.count) lines, \(snapshot.text.count) characters")
        for line in lines.prefix(8) {
            print("  | \(line.prefix(80))")
        }
    }
}
