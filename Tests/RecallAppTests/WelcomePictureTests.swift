import AppKit
import RecallKit
import RecallTestSupport
import SwiftUI
import Testing

@testable import RecallApp

private let pictures = ProcessInfo.processInfo.environment["RECALL_FILM"]

@Suite(.serialized)
struct OffscreenCheck {
    @MainActor
    @Test(.enabled(if: pictures != nil), arguments: ["light", "dark"])
    func openAgain(tag: String) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let look = NSAppearance(named: tag == "dark" ? .darkAqua : .aqua)
        NSApplication.shared.appearance = look
        let model = OnboardingModel(
            loginItem: LoginItem(service: FakeLoginItemService()),
            check: { PermissionReport(accessibility: .denied, screenRecording: .granted, microphone: .granted) },
            ask: { _ in }, openSettings: { _ in }, guide: { _ in }, endGuide: {}, menuBarItemShown: { true })
        model.isReturning = true
        let view = OnboardingView(
            model: model, claudeCommand: "recall connect", runConnect: { _ in .failed(127) }, onSkip: {}, onFinish: {})
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.appearance = look
        let content = try #require(window.contentView)
        for _ in 0..<20 {
            content.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        let size = content.bounds.size
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        content.cacheDisplay(in: content.bounds, to: rep)
        print("OFFSCREEN again-\(tag) size \(size) visible \(window.isVisible) summary \(model.returnSummary ?? "none")")
        #expect(!window.isVisible)
        let url = URL(fileURLWithPath: pictures!).appendingPathComponent("again-\(tag).png")
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        window.close()
    }
}
