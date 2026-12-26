import AppKit
import RecallKit
import Testing

@testable import RecallApp

@MainActor
private final class Closes {
    var count = 0
}

@MainActor
struct AIAppsWindowTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("recall-ai-apps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func access(in folder: URL) -> VisualAccessModel {
        VisualAccessModel(
            connections: { [] },
            registrations: VisualRegistrations(dataDirectory: folder),
            recall: folder.appendingPathComponent("recall"),
            permissionChanged: { _ in },
            endSession: { _ in }
        )
    }

    @Test(arguments: [
        (NSRect(x: 0, y: 72, width: 1280, height: 698), true),
        (NSRect(x: 0, y: 72, width: 1024, height: 538), true),
        (NSRect(x: 0, y: 72, width: 1280, height: 698), false),
    ])
    func theWindowFitsASmallScreen(visible: NSRect, images: Bool) async throws {
        _ = NSApplication.shared
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let owner = AIAppsWindow(
            dataDirectory: folder,
            visual: images ? access(in: folder) : nil
        )
        let window = owner.makeWindow(on: nil)
        owner.fit(to: visible)
        let wanted = AIAppsView.height(
            images: images,
            room: OnboardingWindow.contentHeight(in: visible)
        )
        for _ in 0..<100 {
            window.contentView?.layoutSubtreeIfNeeded()
            if window.contentLayoutRect.height == wanted { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(window.contentLayoutRect.height == wanted)
        #expect(window.frame.height <= visible.height)
        #expect(!window.isVisible)
    }

    @Test func aLargeScreenKeepsTheUsualHeights() {
        #expect(AIAppsView.height(images: true, room: 1_000) == 720)
        #expect(AIAppsView.height(images: false, room: 1_000) == 452)
        #expect(AIAppsView.height(images: true, room: .infinity) == 720)
    }

    @Test func onlyCommandWClosesTheWindow() throws {
        _ = NSApplication.shared
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = AIAppsWindow(dataDirectory: folder).makeWindow(on: nil)
        let closed = Closes()
        let watch = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: nil
        ) { _ in MainActor.assumeIsolated { closed.count += 1 } }
        defer { NotificationCenter.default.removeObserver(watch) }
        func press(
            _ key: String,
            _ flags: NSEvent.ModifierFlags,
            held: Bool = false
        ) throws -> Bool {
            window.performKeyEquivalent(
                with: try #require(
                    NSEvent.keyEvent(
                        with: .keyDown,
                        location: .zero,
                        modifierFlags: flags,
                        timestamp: 0,
                        windowNumber: 0,
                        context: nil,
                        characters: key,
                        charactersIgnoringModifiers: key,
                        isARepeat: held,
                        keyCode: 13
                    )
                )
            )
        }
        #expect(try !press("w", []) && !press("w", [.command, .shift]) && !press("e", .command))
        #expect(try press("w", .command, held: true))
        #expect(closed.count == 0)
        #expect(try press("w", .command))
        #expect(closed.count == 1)
    }
}
