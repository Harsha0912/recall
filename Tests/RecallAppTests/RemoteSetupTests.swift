import AppKit
import Observation
import RecallProcessTestSupport
import Testing

@testable import RecallApp

@MainActor
private final class RemoteSelectionProbe: NSView {
    var receivedCopy = false
    override var acceptsFirstResponder: Bool { true }

    @objc func copy(_ sender: Any?) {
        receivedCopy = true
    }
}

@MainActor
struct SetupNode {
    let object: AnyObject

    var role: NSAccessibility.Role? {
        let read: (() -> NSAccessibility.Role?)? = object.accessibilityRole
        return read?() ?? nil
    }

    var label: String? {
        let read: (() -> String?)? = object.accessibilityLabel
        return read?() ?? nil
    }

    var value: String? {
        let read: (() -> Any?)? = object.accessibilityValue
        return (read?() ?? nil) as? String
    }

    var frame: NSRect? {
        let read: (() -> NSRect)? = object.accessibilityFrame
        return read?()
    }

    var descendants: [Self] {
        let read = NSSelectorFromString("accessibilityChildrenInNavigationOrder")
        guard object.responds(to: read),
            let children = object.perform(read)?.takeUnretainedValue() as? NSArray
        else { return [] }
        return children.flatMap {
            let child = Self(object: $0 as AnyObject)
            return [child] + child.descendants
        }
    }

    func press() -> Bool {
        let act: (() -> Bool)? = object.accessibilityPerformPress
        return act?() ?? false
    }
}

@MainActor
struct SetupPanel {
    let controller: SearchPanelController
    let settings: SettingsModel
    let window: NSWindow
    fileprivate let nodes: [SetupNode]

    static func open(_ model: any RemoteSetupModel) throws -> (SearchPanelController, SettingsModel)
    {
        _ = NSApplication.shared
        let controller = SearchPanelController()
        controller.present = { _ in }
        controller.restore = { _ in }
        controller.frontmost = { nil }
        controller.hasModalWindow = { false }
        controller.pointer = { NSPoint(x: 100, y: 100) }
        controller.displays = {
            [PanelDisplay(id: 1, visible: NSRect(x: 0, y: 0, width: 1200, height: 1000))]
        }
        let settings = SettingsModel(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            usage: { nil },
            handle: { _ in Issue.record("Unexpected settings action") }
        )
        settings.remote = model
        settings.present(.aiApps, state: MenuState())
        settings.openRemote()
        controller.show(search: nil, state: MenuState(), settings: settings) { _ in false }
        return (controller, settings)
    }

    init(_ model: any RemoteSetupModel, frame: String, appearance: NSAppearance.Name = .darkAqua)
        throws
    {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: NSNumber(value: true),
            with: "AXEnhancedUserInterface"
        )
        let (controller, settings) = try Self.open(model)
        let window = try #require(controller.window)
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(NSSize(width: 720, height: 900))
        try self.init(controller: controller, settings: settings, window: window, frame: frame)
    }

    func again(_ frame: String) async throws -> Self {
        for _ in 0..<10 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        return try Self(controller: controller, settings: settings, window: window, frame: frame)
    }

    func showing(_ window: NSWindow, _ frame: String) async throws -> Self {
        window.setContentSize(NSSize(width: 720, height: 900))
        for _ in 0..<10 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        return try Self(controller: controller, settings: settings, window: window, frame: frame)
    }

    func leave() { #expect(controller.handle(53)) }

    private init(
        controller: SearchPanelController,
        settings: SettingsModel,
        window: NSWindow,
        frame: String
    ) throws {
        self.controller = controller
        self.settings = settings
        self.window = window
        let host = try #require(window.contentView)
        host.layoutSubtreeIfNeeded()
        #expect(!window.isVisible)
        #expect(window.sharingType == .readOnly)
        if let dir = ProcessInfo.processInfo.environment["RECALL_REMOTE_PANEL_EVIDENCE"] {
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent(frame + ".png"))
        }
        nodes = SetupNode(object: host).descendants
        for node in nodes where node.role == .button || node.role == .staticText {
            guard let frame = node.frame, !frame.isEmpty else { continue }
            let bounds = host.convert(window.convertFromScreen(frame), from: nil)
            #expect(host.bounds.insetBy(dx: -1, dy: -1).contains(bounds))
        }
    }

    func contains(_ text: String) -> Bool {
        !text.isEmpty && nodes.contains { $0.value == text || $0.label == text }
    }

    func hasButton(_ title: String) -> Bool {
        nodes.contains { $0.role == .button && $0.label == title }
    }

    func box(_ title: String) -> NSRect? {
        guard let host = window.contentView,
            let frame = SetupNode(object: host).descendants.first(where: {
                $0.label == title || $0.value == title
            })?
            .frame
        else { return nil }
        return host.convert(window.convertFromScreen(frame), from: nil)
    }

    func shows(_ title: String) -> Bool {
        guard let host = window.contentView, let box = box(title) else { return false }
        return !box.isEmpty && host.bounds.insetBy(dx: -1, dy: -1).contains(box)
    }

    func press(_ title: String) -> Bool {
        nodes.first { $0.role == .button && $0.label == title }?.press() == true
    }

    func commandC(_ modifiers: NSEvent.ModifierFlags = .command, repeated: Bool = false) throws
        -> Bool
    {
        let key = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "c",
                charactersIgnoringModifiers: "c",
                isARepeat: repeated,
                keyCode: 8
            )
        )
        return window.performKeyEquivalent(with: key)
    }
}

@MainActor
@Suite(.serialized)
struct RemoteSetupTests {
    private let name =
        String(repeating: "a", count: 63) + "." + String(repeating: "b", count: 63) + ".ts.net"

    @Test func remoteSetupCopyAndSharing() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString
        )
        let access = RemoteAccess(
            directory: directory,
            proposedHost: { name },
            clipboard: RemoteClipboard(pasteboard: { board })
        )
        access.update(suspended: false, images: false)
        await access.checkRoute()?.value
        try #require(access.proposed == name)
        let expected = "https://\(name):8443/mcp"
        let panel = try SetupPanel(access, frame: "proposed")
        #expect(panel.hasButton("Start Personal Funnel"))
        #expect(panel.contains(expected))
        try #require(panel.press("Copy URL"))
        #expect(board.string(forType: .string) == expected)
        board.clearContents()
        let responder = RemoteSelectionProbe()
        let window = panel.window
        window.contentView?.addSubview(responder)
        try #require(window.makeFirstResponder(responder))
        try #require(window.firstResponder === responder)
        let version = board.changeCount
        #expect(try !panel.commandC([.command, .shift]))
        #expect(try panel.commandC(repeated: true))
        #expect(board.changeCount == version)
        #expect(try panel.commandC())
        #expect(board.string(forType: .string) == expected)
        #expect(!responder.receivedCopy)
        #expect(!window.isVisible)
    }

    @Test func aFailedRecheckClearsTheProposedAddress() async {
        var attempt = 0
        let access = RemoteAccess(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            proposedHost: {
                attempt += 1
                if attempt > 1 { throw FunnelProblem.offline }
                return name
            }
        )
        access.update(suspended: false, images: false)
        await access.checkRoute()?.value
        #expect(access.proposed == name)
        await access.checkRoute()?.value
        #expect(access.proposed == nil)
    }

    @Test func closingSetupRetiresAnUnpairedAddress() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var attempt = 0
        let access = RemoteAccess(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            proposedHost: {
                attempt += 1
                return attempt == 1 ? "old.example.ts.net" : "new.example.ts.net"
            },
            clipboard: RemoteClipboard(pasteboard: { board })
        )
        access.update(suspended: false, images: false)
        await access.checkRoute()?.value
        let first = try SetupPanel(access, frame: "before-close")
        try #require(first.hasButton("Copy URL"))
        first.leave()
        #expect(access.proposed == nil)
        let reopened = try SetupPanel(access, frame: "after-close")
        #expect(!reopened.hasButton("Copy URL"))
        let version = board.changeCount
        #expect(try !reopened.commandC())
        #expect(board.changeCount == version)
        await access.checkRoute()?.value
        #expect(try reopened.commandC())
        #expect(board.string(forType: .string) == "https://new.example.ts.net:8443/mcp")
    }

    @Test func routeButtonsRegisterTheCheckBeforeClosing() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for recheck in [false, true] {
            let access = RemoteAccess(
                directory: FileManager.default.temporaryDirectory.appendingPathComponent(
                    UUID().uuidString
                ),
                proposedHost: { "desk.example.ts.net" },
                clipboard: RemoteClipboard(pasteboard: { board })
            )
            access.update(suspended: false, images: false)
            if recheck { await access.checkRoute()?.value }
            let panel = try SetupPanel(access, frame: recheck ? "press-recheck" : "press-check")
            try #require(panel.press(recheck ? "Check Again" : "Check Tailscale"))
            #expect(access.checking)
            #expect(access.server == nil)
            panel.leave()
            #expect(!access.checking)
            #expect(access.proposed == nil)
            #expect(access.server == nil)
        }
    }

    @Test func closingBeforeTheQueuedCheckRunsSkipsHostLookup() async throws {
        var attempts = 0
        let access = RemoteAccess(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            proposedHost: {
                attempts += 1
                return "desk.example.ts.net"
            }
        )
        access.update(suspended: false, images: false)
        let queued = try #require(access.checkRoute())
        access.setupClosed()
        await queued.value
        #expect(attempts == 0)
        #expect(!access.checking)
        #expect(access.proposed == nil)
        #expect(access.server == nil)
    }

    @Test func recheckingRecoversWithoutCopyingAnOldHost() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var attempt = 0
        let access = RemoteAccess(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            proposedHost: {
                attempt += 1
                if attempt == 2 { throw FunnelProblem.permission }
                return attempt == 1 ? "old.example.ts.net" : "desk.example.ts.net"
            },
            clipboard: RemoteClipboard(pasteboard: { board })
        )
        access.update(suspended: false, images: true)
        let start = try SetupPanel(access, frame: "start")
        #expect(start.hasButton("Check Tailscale"))
        #expect(!start.hasButton("Copy URL"))
        await access.checkRoute()?.value
        let old = try #require(access.server)
        access.copyURL(old)
        #expect(!access.urlStatus.isEmpty)
        let previous = board.changeCount
        await access.checkRoute()?.value
        #expect(access.urlStatus.isEmpty)
        let denied = try SetupPanel(access, frame: "unavailable")
        #expect(denied.contains(FunnelProblem.permission.message))
        #expect(!denied.hasButton("Start Personal Funnel"))
        #expect(!denied.hasButton("Copy URL"))
        await access.checkRoute()?.value
        let recovered = try SetupPanel(access, frame: "proposed-normal")
        #expect(recovered.contains("https://desk.example.ts.net:8443/mcp"))
        access.copyURL(old)
        #expect(board.changeCount == previous)
        try #require(recovered.press("Copy URL"))
        #expect(board.string(forType: .string) == "https://desk.example.ts.net:8443/mcp")
        let copied = try await recovered.again("proposed-copied")
        #expect(copied.contains(access.urlStatus))
        access.update(suspended: true, images: true)
        access.update(suspended: false, images: true)
        #expect(access.proposed == nil)
        #expect(access.urlStatus.isEmpty)
    }

    @Test(.timeLimit(.minutes(10))) func aCheckCannotCrossAPauseAndResume() async throws {
        var resume: CheckedContinuation<String, Never>?
        let access = RemoteAccess(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            proposedHost: { await withCheckedContinuation { resume = $0 } }
        )
        access.update(suspended: false, images: false)
        let check = try #require(access.checkRoute())
        try await waitUntil("the check to begin") { resume != nil }
        let pending = try #require(resume)
        access.update(suspended: true, images: false)
        access.update(suspended: false, images: false)
        pending.resume(returning: name)
        await check.value
        #expect(access.proposed == nil)
    }
}

@MainActor @Observable
private final class ReturningSetup: RemoteSetupModel {
    let clipboard: RemoteClipboard
    var connection: RemoteSetupConnection?
    var proposed: String?
    var status = "Route ready"
    var checking = false
    var suspended = false
    var imagesEnabled = true
    var stopping = false
    var invalid = false
    var quitBlocked = false
    var lastHandshake: Date?
    var urlStatus: String { clipboard.urlStatus }
    var copyStatus: String { clipboard.authorizationStatus }

    init(host: String, clipboard: RemoteClipboard) {
        self.clipboard = clipboard
        connection = RemoteSetupConnection(
            host: host,
            verifiedHost: host,
            images: false,
            fullImages: false
        )
    }

    func copyURL(_ expected: FunnelServer) {
        guard expected == server else { return }
        clipboard.copyURL(expected)
    }

    func copyAuthorization(for pairingID: UUID) {
        let item = NSPasteboardItem()
        guard connection?.pairingID == pairingID, server != nil,
            item.setData(Data(), forType: .init("test.generated.marker")),
            clipboard.copyAuthorization(item)
        else { return }
    }

    func retry() { stopping = true }
    func stop() { connection = nil }
    func setupClosed() { proposed = nil }
    func setupFocused() { clipboard.refreshOwnership() }
    func checkRoute() -> Task<Void, Never>? {
        Issue.record("Unexpected route check")
        return nil
    }
    func pair(images: Bool, full: Bool) { Issue.record("Unexpected pairing") }
}

extension RemoteSetupTests {
    @Test func copyButtonsThatAppearCountAsNewControls() {
        let model = ReturningSetup(
            host: "desk.example.ts.net",
            clipboard: RemoteClipboard(pasteboard: { .withUniqueName() })
        )
        let (rows, buttons) = (model.rows, model.buttons)
        model.checking = true
        #expect(model.server == nil && model.rows != rows)
        #expect(model.buttons == buttons)
        model.checking = false
        #expect(model.server != nil && model.rows == rows)
        model.stop()
        #expect(model.buttons != buttons)
    }

    @Test func stopSaysWhoItDisconnectsWithoutScrolling() async throws {
        let model = ReturningSetup(
            host: "desk.example.ts.net",
            clipboard: RemoteClipboard(pasteboard: { .withUniqueName() })
        )
        let page = try SetupPanel(model, frame: "stop-usual")
        defer { page.controller.dismiss() }
        page.window.setContentSize(PanelPlaces.size)
        for _ in 0..<10 {
            page.window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let line = "All clients share the same access. Stop and Revoke disconnects them all."
        #expect(page.shows(line) && page.shows("Stop and Revoke"))
        #expect(try #require(page.box(line)).maxY <= #require(page.box("Stop and Revoke")).minY)
    }

    @Test func pausedRetryKeepsCleanupGuidanceWithoutCopyControls() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = ReturningSetup(
            host: "desk.example.ts.net",
            clipboard: RemoteClipboard(pasteboard: { board })
        )
        model.suspended = true
        let paused = try SetupPanel(model, frame: "paused-ready")
        #expect(!paused.contains("Route ready"))
        try #require(paused.press("Retry Connection"))
        try #require(model.stopping)
        model.connection = RemoteSetupConnection(
            host: "desk.example.ts.net",
            verifiedHost: nil,
            images: false,
            fullImages: false
        )
        model.status = "Access blocked. Check Tailscale and retry stopping the route."
        model.stopping = false
        let failed = try SetupPanel(model, frame: "paused-retry-failed")
        #expect(failed.contains(model.status))
        #expect(failed.hasButton("Stop and Revoke"))
        #expect(failed.hasButton("Retry Connection"))
        #expect(!failed.hasButton("Copy URL"))
        #expect(!failed.hasButton("Copy Authorization"))
        #expect(!failed.contains("https://desk.example.ts.net:8443/mcp"))
        let version = board.changeCount
        #expect(try !failed.commandC())
        #expect(board.changeCount == version)
    }

    @Test func readyAndReturningSetupKeepTheURLSeparate() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = RemoteClipboard(pasteboard: { board })
        let model = ReturningSetup(host: "desk.example.ts.net", clipboard: clipboard)
        let expected = "https://desk.example.ts.net:8443/mcp"
        let ready = try SetupPanel(model, frame: "ready")
        try #require(ready.contains(expected))
        try #require(ready.press("Copy URL"))
        #expect(board.string(forType: .string) == expected)
        let copied = try SetupPanel(model, frame: "url-copied")
        #expect(copied.contains(model.urlStatus))
        try #require(copied.press("Copy Authorization"))
        let version = board.changeCount
        let protected = try SetupPanel(model, frame: "authorization-copied")
        #expect(protected.hasButton("Copy Authorization"))
        try #require(protected.press("Copy URL"))
        #expect(try protected.commandC())
        #expect(board.changeCount == version)
        let warning = try SetupPanel(model, frame: "protected")
        #expect(warning.contains(model.urlStatus))
        #expect(model.urlStatus.contains("Paste or save"))
        #expect(warning.contains(model.copyStatus))
        board.clearContents()
        try #require(board.setString("new sample", forType: .string))
        model.setupFocused()
        #expect(model.urlStatus.isEmpty)
        #expect(model.copyStatus.isEmpty)
        model.lastHandshake = Date(timeIntervalSince1970: 1_700_000_000)
        let returning = try SetupPanel(model, frame: "reopened", appearance: .aqua)
        #expect(returning.contains(expected))
        #expect(returning.hasButton("Copy Authorization"))
        #expect(try returning.commandC())
        clipboard.clearAuthorization()
        #expect(board.string(forType: .string) == expected)
        try #require(returning.press("Copy Authorization"))
        #expect(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
    }

    @Test func noCopyForUnverifiedPausedOrRevokedConnections() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = ReturningSetup(
            host: "desk.example.ts.net",
            clipboard: RemoteClipboard(pasteboard: { board })
        )
        let verified = model.connection
        let version = board.changeCount
        func verifyHidden(_ frame: String) throws {
            let panel = try SetupPanel(model, frame: frame)
            #expect(model.server == nil)
            #expect(!panel.hasButton("Copy URL"))
            #expect(!panel.hasButton("Copy Authorization"))
            #expect(!panel.contains("https://desk.example.ts.net:8443/mcp"))
            #expect(try !panel.commandC())
            #expect(board.changeCount == version)
        }
        model.suspended = true
        try verifyHidden("paused")
        model.suspended = false
        model.connection = RemoteSetupConnection(
            host: "desk.example.ts.net",
            verifiedHost: "other.example.ts.net",
            images: true,
            fullImages: false
        )
        model.status = FunnelProblem.differentHost.message
        try verifyHidden("changed")
        model.connection = RemoteSetupConnection(
            host: "desk.example.ts.net",
            verifiedHost: nil,
            images: false,
            fullImages: false
        )
        model.status = FunnelProblem.offline.message
        try verifyHidden("failed")
        model.connection = verified
        model.status = "Retrying connection…"
        model.retry()
        try verifyHidden("retrying")
        model.stopping = false
        try #require(model.server != nil)
        model.stop()
        model.status = "Off"
        try verifyHidden("revoked")
    }

    @Test func malformedOrStaleHostCannotReachClipboard() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let good = "desk.example.ts.net"
        let invalid = [
            good + "/extra", good + "?query", good + "#fragment", "https://" + good,
            good + ":8443", good + "\n", "name@" + good,
            String(repeating: "x", count: 64) + ".example.ts.net",
        ]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString
        )
        let clipboard = RemoteClipboard(pasteboard: { board })
        let stale = try #require(FunnelServer(good))
        let version = board.changeCount
        for host in invalid + ["other.example.ts.net"] {
            let access = RemoteAccess(
                directory: directory,
                proposedHost: { host },
                clipboard: clipboard
            )
            access.update(suspended: false, images: false)
            await access.checkRoute()?.value
            #expect((access.server == nil) == invalid.contains(host))
            access.copyURL(stale)
            #expect(board.changeCount == version)
        }
    }

    @Test func longReadyAddressWithWarningsFitsAndCanRetryCopy() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var writes = 0
        let clipboard = RemoteClipboard(pasteboard: { board }) { board, item in
            writes += 1
            return writes > 1 && board.writeObjects([item])
        }
        let model = ReturningSetup(host: name, clipboard: clipboard)
        model.connection = RemoteSetupConnection(
            host: name,
            verifiedHost: name,
            images: true,
            fullImages: true
        )
        model.imagesEnabled = false
        let ready = try SetupPanel(model, frame: "ready-long")
        try #require(ready.press("Copy URL"))
        let failure = try SetupPanel(model, frame: "failed-copy", appearance: .aqua)
        #expect(failure.contains(model.urlStatus))
        #expect(model.urlStatus.contains("Try Copy URL again"))
        try #require(failure.press("Copy URL"))
        #expect(board.string(forType: .string) == "https://\(name):8443/mcp")
        model.copyAuthorization(for: try #require(model.connection?.pairingID))
        model.copyURL(try #require(model.server))
        let protected = try SetupPanel(model, frame: "protected-long", appearance: .aqua)
        #expect(protected.contains(model.urlStatus))
        #expect(protected.contains(model.copyStatus))
        #expect(protected.hasButton("Stop and Revoke"))
    }
}

extension RemoteSetupTests {
    @Test func aReadyTextPairingDoesNotWaitForAHandshake() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = ReturningSetup(
            host: "desk.example.ts.net",
            clipboard: RemoteClipboard(pasteboard: { board })
        )
        let connect = "Route ready. Clients with the current authorization can connect."
        let wait = "Route ready. Waiting for the first client handshake."
        let text = try SetupPanel(model, frame: "text-only-ready")
        #expect(text.contains(connect))
        #expect(!text.contains(wait))
        model.connection = RemoteSetupConnection(
            host: "desk.example.ts.net",
            verifiedHost: "desk.example.ts.net",
            images: true,
            fullImages: false
        )
        let images = try SetupPanel(model, frame: "images-ready")
        #expect(images.contains(wait))
        #expect(!images.contains(connect))
    }
}
