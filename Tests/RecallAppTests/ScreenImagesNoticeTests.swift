import AppKit
import RecallKit
import SwiftUI
import Testing

@testable import RecallApp

@MainActor
struct ScreenImagesNoticeTests {
    @Test func theAIAppsWindowSaysImagesComeWithALaterUpdate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "recall-notice-\(UUID().uuidString)"
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = VisualAccessModel(
            connections: { [] },
            registrations: VisualRegistrations(dataDirectory: root),
            recall: URL(fileURLWithPath: "/Applications/Recall.app/Contents/MacOS/recall"),
            permissionChanged: { _ in },
            endSession: { _ in },
            lookupIssues: { [:] },
            outcomes: { [:] }
        )
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: NSNumber(value: true),
            with: "AXEnhancedUserInterface"
        )
        let window = NSWindow(
            contentViewController: NSHostingController(
                rootView: VisualAccessSection(model: model).frame(width: 496)
            )
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for _ in 0..<10 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let nodes = SetupNode(object: try #require(window.contentView)).descendants
        let notice =
            "Images don’t work yet: AI apps only get text from Recall. Allow only what you want to share. Recall keeps your choice, and it takes effect with a later update."
        #expect(nodes.contains { $0.value == notice || $0.label == notice })
        #expect(!window.isVisible)
    }
}
