import AppKit
import Testing

@testable import RecallApp

@MainActor
struct RemotePageTests {
    private func access(
        _ host: @escaping @MainActor () async throws -> String = {
            "desk.example.ts.net"
        }
    ) -> RemoteAccess {
        let access = RemoteAccess(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            proposedHost: host
        )
        access.update(suspended: false, images: false)
        return access
    }

    private func resign(_ panel: SearchPanelController) throws {
        let window = try #require(panel.window)
        panel.windowDidResignKey(
            Notification(name: NSWindow.didResignKeyNotification, object: window)
        )
    }

    @Test func leavingThePageReturnsToCloudAIAppsAndKeepsSettingsOpen() throws {
        for (code, flags) in [(UInt16(53), NSEvent.ModifierFlags()), (13, .command)] {
            let (panel, settings) = try SetupPanel.open(access())
            defer { panel.dismiss() }
            let window = try #require(panel.window)
            let frame = window.frame
            #expect(panel.handle(code, flags))
            #expect(panel.window?.frame == frame && panel.model?.settings === settings)
            #expect(settings.page == nil && settings.section == .cloudApps)
        }
    }

    @Test func thePageStaysOpenWhileYouUseAnotherApp() throws {
        let (panel, settings) = try SetupPanel.open(access())
        defer { panel.dismiss() }
        let window = try #require(panel.window)
        #expect(window.level == .normal && window.sharingType == .readOnly)
        #expect(window.title == "Remote MCP")
        #expect(!window.collectionBehavior.contains(.transient))
        try resign(panel)
        panel.activated(NSWorkspace.shared.runningApplications.first)
        #expect(panel.window === window && window.level == .normal)
        panel.windowDidBecomeKey(
            Notification(name: NSWindow.didBecomeKeyNotification, object: window)
        )
        #expect(window.level == .normal && settings.page == .remoteMCP)

        settings.closePage()
        let back = try #require(panel.window)
        #expect(back.level == .floating && back.title == "Recall Search")
        #expect(back.collectionBehavior.contains(.transient))
        try resign(panel)
        #expect(panel.window == nil)
    }

    @Test func aSharedPageNeverTurnsIntoSettingsOrSearch() throws {
        for way in 0..<4 {
            let (panel, settings) = try SetupPanel.open(access())
            defer { panel.dismiss() }
            let shared = try #require(panel.window)
            let host = shared.contentView
            #expect(shared.showsPage && host != nil)
            switch way {
            case 0: settings.closePage()
            case 1: settings.section = .storage
            case 2: panel.model?.returnToSearch()
            default: panel.show(search: nil, state: MenuState()) { _ in false }
            }
            let next = try #require(panel.window)
            #expect(next !== shared && !next.showsPage && next.contentView != nil, "\(way)")
            #expect(shared.contentView !== host && !shared.isVisible, "\(way)")
            #expect(shared.delegate == nil && next.model === panel.model, "\(way)")
            settings.openRemote()
            if way < 2 { #expect(panel.window !== next && panel.window?.showsPage == true) }
        }
    }

    @Test func openingItAgainKeepsTheAddressYouWereReviewing() async throws {
        let access = access()
        let (panel, settings) = try SetupPanel.open(access)
        defer { panel.dismiss() }
        await access.checkRoute()?.value
        try #require(access.server != nil)
        settings.openRemote()
        panel.show(search: nil, state: MenuState(), settings: settings) { _ in false }
        #expect(access.server != nil && settings.page == .remoteMCP)
        settings.closePage()
        #expect(access.server == nil)
    }

    @Test func everyWayOutCancelsAnUnfinishedCheck() async throws {
        for way in 0..<4 {
            let access = access()
            let (panel, settings) = try SetupPanel.open(access)
            defer { panel.dismiss() }
            let check = try #require(access.checkRoute())
            #expect(access.checking)
            switch way {
            case 0: settings.closePage()
            case 1: settings.section = .storage
            case 2: panel.model?.returnToSearch()
            default: panel.dismiss()
            }
            await check.value
            #expect(!access.checking && access.proposed == nil && access.server == nil, "\(way)")
        }
    }

    @Test func commandCCopiesTheAddressOnlyOnItsPage() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let access = RemoteAccess(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            proposedHost: { "desk.example.ts.net" },
            clipboard: RemoteClipboard(pasteboard: { board })
        )
        access.update(suspended: false, images: false)
        await access.checkRoute()?.value
        let page = try SetupPanel(access, frame: "page-proposed")
        defer { page.controller.dismiss() }
        #expect(
            page.hasButton("Back to Cloud AI Apps") && !page.hasButton("Close Quick Search")
        )
        #expect(try page.commandC())
        #expect(board.string(forType: .string) == "https://desk.example.ts.net:8443/mcp")
        let version = board.changeCount
        page.settings.closePage()
        await access.checkRoute()?.value
        try #require(access.server != nil)
        _ = try page.commandC()
        #expect(board.changeCount == version)
    }

    private final class TypedText: NSTextView {
        var copies = 0
        override func copy(_ sender: Any?) { copies += 1 }
    }

    @Test func commandCCopiesSelectedSearchTextBeforeTheAddress() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let access = RemoteAccess(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            proposedHost: { "desk.example.ts.net" },
            clipboard: RemoteClipboard(pasteboard: { board })
        )
        access.update(suspended: false, images: false)
        await access.checkRoute()?.value
        let page = try SetupPanel(access, frame: "page-search-copy")
        defer { page.controller.dismiss() }
        let typed = TypedText()
        typed.isFieldEditor = true
        typed.string = "remote"
        typed.setSelectedRange(NSRange(location: 0, length: 6))
        try #require(page.window.contentView).addSubview(typed)
        try #require(page.window.makeFirstResponder(typed))
        let version = board.changeCount
        #expect(try page.commandC())
        #expect(typed.copies == 1 && board.changeCount == version)
        typed.setSelectedRange(NSRange(location: 6, length: 0))
        #expect(try page.commandC())
        #expect(typed.copies == 1)
        #expect(board.string(forType: .string) == "https://desk.example.ts.net:8443/mcp")
    }

    @Test func aShrunkenPanelGrowsSoTheWarningsAreInViewOnThisPage() throws {
        let (panel, settings) = try SetupPanel.open(access())
        defer { panel.dismiss() }
        let window = try #require(panel.window)
        settings.closePage()
        let small = try #require(panel.window)
        small.setContentSize(PanelPlaces.least)
        #expect(small.frame.size == PanelPlaces.least)
        #expect(small.contentMinSize == PanelPlaces.least)
        settings.openRemote()
        let page = try #require(panel.window)
        #expect(page.frame.size == PanelPlaces.size && page.contentMinSize == PanelPlaces.size)
    }

    @Test func everyWarningIsInViewBesideStartAtTheUsualSize() async throws {
        let access = access()
        access.update(suspended: false, images: true)
        await access.checkRoute()?.value
        let page = try SetupPanel(access, frame: "page-usual")
        defer { page.controller.dismiss() }
        page.window.setContentSize(NSSize(width: 720, height: 490))
        for _ in 0..<10 {
            page.window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let host = try #require(page.window.contentView)
        try #require(host.isFlipped)
        let choices = try #require(page.box("Include eligible saved screen images"))
        for text in [
            "Open a public HTTPS endpoint with Tailscale Funnel. Anyone with the copied header can search all shared history, including screen text and speech transcripts, until you stop access here. This persists across launches.",
            "This Mac must stay online and awake. Recall hosts no cloud copy. Provider charges may apply.",
            "Recall saves the authorization value in Keychain. Paste it only into a trusted client. Clipboard managers may retain it.",
            "https://desk.example.ts.net:8443/mcp",
            "Use this address as the server URL. It goes live after you start the funnel.",
        ] {
            #expect(page.shows(text), "\(text)")
            #expect(try #require(page.box(text)).maxY <= choices.minY - 13, "\(text)")
        }
        for text in [
            "Include eligible saved screen images",
            "Allow full images without asking each time",
            "Images can contain visible secrets. Text masking does not apply to pixels. Images don’t work yet. What you allow takes effect with a later update.",
            "Start Personal Funnel",
        ] {
            #expect(page.shows(text), "\(text)")
        }
    }

    @Test func clicksWaitUntilNewButtonsHaveSettled() async {
        let clicks = SettledControls()
        let checking = [false, false, false, false]
        let starting = [false, false, false, true]
        #expect(!clicks.accepts(checking))
        await clicks.settle(checking, after: .zero)
        #expect(clicks.accepts(checking) && !clicks.accepts(starting))
        let replaced = Task { await clicks.settle(starting, after: .seconds(5)) }
        replaced.cancel()
        await replaced.value
        #expect(!clicks.accepts(starting) && !clicks.accepts(checking))
        await clicks.settle(starting, after: .zero)
        #expect(clicks.accepts(starting) && !clicks.accepts(checking))
    }

    @Test func holdingCommandWLeavesThePageAndKeepsSettingsOpen() throws {
        let (panel, settings) = try SetupPanel.open(access())
        defer { panel.dismiss() }
        for held in [false, true, true] {
            let window = try #require(panel.window)
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: .command,
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    characters: "w",
                    charactersIgnoringModifiers: "w",
                    isARepeat: held,
                    keyCode: 13
                )
            )
            #expect(window.performKeyEquivalent(with: event))
        }
        #expect(panel.window != nil && settings.page == nil && settings.section == .cloudApps)
    }

    @Test func cleanupCanBeReachedWhileTheMacCountsAsLocked() throws {
        let access = access()
        access.quitFailed()
        let (panel, settings) = try SetupPanel.open(access)
        panel.dismiss()
        var away = MenuState()
        away.isAway = true
        settings.openRemote()
        panel.show(search: nil, state: away, settings: settings) { _ in false }
        let window = try #require(panel.window)
        panel.update(away, away: true, search: nil)
        panel.sessionEnded()
        #expect(panel.window === window && settings.cleaningUp && access.server == nil)
        panel.dismiss()

        let (other, ordinary) = try SetupPanel.open(self.access())
        other.dismiss()
        ordinary.openRemote()
        other.show(search: nil, state: away, settings: ordinary) { _ in false }
        #expect(other.window == nil)

        let (open, _) = try SetupPanel.open(self.access())
        open.sessionEnded()
        #expect(open.window == nil)
    }

    @Test func aFailedQuitShowsOnlyCleanupAndCanBeOpenedAgain() throws {
        let access = access()
        var asked: [Bool] = []
        access.openPage = { asked.append($0) }
        access.quitFailed()
        #expect(asked == [false] && access.quitBlocked)
        access.show()
        #expect(asked == [false, true])
        let page = try SetupPanel(access, frame: "page-cleanup")
        #expect(page.settings.cleaningUp)
        #expect(page.hasButton("Retry Quit"))
        #expect(page.contains("Keep Recall open until cleanup succeeds."))
        #expect(!page.hasButton("Back to Cloud AI Apps") && !page.contains("Storage"))
        #expect(!page.hasButton("Check Tailscale"))
        #expect(page.controller.handle(53))
        #expect(page.controller.window == nil && access.quitBlocked)
        let again = try SetupPanel(access, frame: "page-cleanup-again")
        #expect(again.hasButton("Retry Quit"))
        #expect(again.controller.handle(13, .command))
        #expect(again.controller.window == nil)
    }

    @Test func theSecondHalfOfADoubleClickCannotPressAnythingOnTheNewPage() throws {
        let (panel, settings) = try SetupPanel.open(access())
        defer { panel.dismiss() }
        settings.closePage()
        func press(_ type: NSEvent.EventType, _ clicks: Int) throws -> Bool {
            let window = try #require(panel.window)
            return window.isLatePress(
                try #require(
                    NSEvent.mouseEvent(
                        with: type,
                        location: NSPoint(x: 300, y: 200),
                        modifierFlags: [],
                        timestamp: 0,
                        windowNumber: window.windowNumber,
                        context: nil,
                        eventNumber: 0,
                        clickCount: clicks,
                        pressure: 1
                    )
                )
            )
        }
        #expect(try !press(.leftMouseDown, 1))
        #expect(try !press(.leftMouseUp, 1))
        settings.openRemote()
        #expect(try press(.leftMouseDown, 2))
        #expect(try press(.leftMouseUp, 2))
        #expect(try !press(.leftMouseDown, 1))
        #expect(try !press(.leftMouseUp, 1))
        settings.closePage()
        #expect(try press(.leftMouseDown, 2))
        #expect(try press(.leftMouseUp, 2))
    }

    @Test func searchingBesideThePageDoesNotLeaveItByAccident() async throws {
        let access = access()
        let (panel, settings) = try SetupPanel.open(access)
        defer { panel.dismiss() }
        await access.checkRoute()?.value
        try #require(access.server != nil)
        panel.isTyping = { _ in true }
        settings.query = "remote mcp"
        try #require(settings.matches.first == .remoteMCP)
        #expect(panel.handle(36))
        #expect(settings.page == .remoteMCP && access.server != nil)
        #expect(panel.handle(53))
        #expect(settings.query.isEmpty && settings.page == .remoteMCP && access.server != nil)
        #expect(panel.handle(53))
        #expect(settings.page == nil && access.server == nil && panel.window != nil)
    }
}
