import AppKit
import RecallWindowBlock
import Testing

extension Trait where Self == ConditionTrait {
    static var opensAWindow: Self {
        .enabled(
            if: RecallMayShowWindows(),
            "Opens a window, so it runs only on a virtual Mac"
        )
    }
}

@_cdecl("recallWindowWasBlocked")
func recallWindowWasBlocked(_ what: UnsafePointer<CChar>) {
    Issue.record(
        """
        Blocked \(String(cString: what)): a test tried to show something on a real Mac. \
        Keep it off screen, or mark the test .opensAWindow.
        """
    )
}

@MainActor
private final class Answers {
    private(set) var all: [NSApplication.ModalResponse] = []
    func append(_ answer: NSApplication.ModalResponse) { all.append(answer) }
}

@MainActor
@Suite(.serialized) struct WindowBlockTests {
    private func stops(_ names: String..., show: () -> Void) {
        RecallPretendRealMac(true)
        defer { RecallPretendRealMac(false) }
        withKnownIssue {
            show()
        } matching: { issue in
            issue.comments.contains { comment in
                names.contains { comment.rawValue.hasPrefix("Blocked \($0):") }
            }
        }
    }

    init() throws {
        try #require(RecallWindowBlockIsComplete())
    }

    private func window() -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: -30_000, y: -30_000, width: 40, height: 40),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        return window
    }

    @Test func noWindowShowsOnARealMac() {
        let window = self.window()
        let child = self.window(), panel = NSPanel()
        stops("makeKeyAndOrderFront:") { window.makeKeyAndOrderFront(nil) }
        stops("orderFront:") { window.orderFront(nil) }
        stops("orderBack:") { window.orderBack(nil) }
        stops("orderFrontRegardless") { window.orderFrontRegardless() }
        stops("orderWindow:relativeTo:") { window.order(.above, relativeTo: 0) }
        stops("setIsVisible:") { window.setIsVisible(true) }
        stops("addChildWindow:ordered:") { window.addChildWindow(child, ordered: .above) }
        stops("orderFront:") { panel.orderFront(nil) }
        window.orderOut(nil)
        #expect(!window.isVisible && !child.isVisible && !panel.isVisible)
        #expect(window.childWindows?.isEmpty != false)
    }

    @Test func noQuestionShowsOnARealMac() {
        let window = self.window()
        let sheet = self.window(), alert = NSAlert(), panels = [NSSavePanel(), NSOpenPanel()]
        let answers = Answers()
        stops("beginSheet:completionHandler:") { window.beginSheet(sheet) { answers.append($0) } }
        stops("beginCriticalSheet:completionHandler:") {
            window.beginCriticalSheet(sheet) { answers.append($0) }
        }
        stops("runModal") { answers.append(alert.runModal()) }
        stops("beginSheetModalForWindow:completionHandler:") {
            alert.beginSheetModal(for: window) { answers.append($0) }
        }
        stops("runModalForWindow:") { answers.append(NSApp.runModal(for: window)) }
        for panel in panels {
            stops("runModal") { answers.append(panel.runModal()) }
            stops("beginWithCompletionHandler:") { panel.begin { answers.append($0) } }
            stops("beginSheetModalForWindow:completionHandler:") {
                panel.beginSheetModal(for: window) { answers.append($0) }
            }
        }
        #expect(answers.all == Array(repeating: .abort, count: 11))
        #expect(!window.isVisible && !sheet.isVisible && !alert.window.isVisible)
        #expect(panels.allSatisfy { !$0.isVisible })
    }

    @Test func noMenuOrPopoverShowsOnARealMac() throws {
        let window = self.window(), popover = NSPopover(), menu = NSMenu()
        let view = try #require(window.contentView)
        popover.contentViewController = NSViewController()
        popover.contentViewController?.view = NSView()
        menu.addItem(withTitle: "Item", action: nil, keyEquivalent: "")
        stops("showRelativeToRect:ofView:preferredEdge:") {
            popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        }
        stops("popUpMenuPositioningItem:atLocation:inView:") {
            _ = menu.popUp(positioning: nil, at: .zero, in: view)
        }
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 0
            )
        )
        stops("popUpContextMenu:withEvent:forView:") {
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        }
        #expect(!popover.isShown)
    }

    @Test func noAppComesForwardOnARealMac() {
        _ = NSApplication.shared
        stops("activate") { NSApp.activate() }
        stops("activateIgnoringOtherApps:") { NSApp.activate(ignoringOtherApps: true) }
        stops("activateWithOptions:") { _ = NSRunningApplication.current.activate(options: []) }
        stops("activateFromApplication:options:") {
            _ = NSRunningApplication.current.activate(from: .current, options: [])
        }
    }

    @Test func nothingOpensInAnotherAppOnARealMac() {
        let workspace = NSWorkspace.shared
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-missing-\(UUID().uuidString)")
        let configuration = NSWorkspace.OpenConfiguration()
        stops("openURL:") { #expect(!workspace.open(missing)) }
        stops("openURL:configuration:completionHandler:") {
            workspace.open(missing, configuration: configuration)
        }
        stops("openApplicationAtURL:configuration:completionHandler:") {
            workspace.openApplication(at: missing, configuration: configuration)
        }
        stops("openURLs:withApplicationAtURL:configuration:completionHandler:") {
            workspace.open([missing], withApplicationAt: missing, configuration: configuration)
        }
        stops("activateFileViewerSelectingURLs:") {
            workspace.activateFileViewerSelecting([missing])
        }
        stops("selectFile:inFileViewerRootedAtPath:") {
            #expect(!workspace.selectFile(missing.path, inFileViewerRootedAtPath: ""))
        }
    }

    @Test func noMenuBarIconOrPopUpShowsOnARealMac() throws {
        _ = NSApplication.shared
        var item: NSStatusItem?
        stops("statusItemWithLength:", "orderWindow:relativeTo:") {
            item = NSStatusBar.system.statusItem(withLength: 20)
        }
        let added = try #require(item)
        #expect(!added.isVisible)
        NSStatusBar.system.removeStatusItem(added)
        let button = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 40, height: 20))
        button.addItem(withTitle: "Item")
        let cell = try #require(button.cell as? NSPopUpButtonCell)
        stops("performClickWithFrame:inView:") {
            cell.performClick(withFrame: button.bounds, in: button)
        }
        stops("attachPopUpWithFrame:inView:") {
            cell.attachPopUp(withFrame: button.bounds, in: button)
        }
    }
}
