import AppKit
import RecallKit
import SwiftUI
import Foundation
@testable import RecallServer
import Testing
import os

@testable import RecallApp

struct RemoteAccessTests {
    @Test func onlyOwnerReadablePairingsResume() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (pairing, _) = RemotePairing.create(fullImages: true)
        let grant = RemoteGrant(version: 1, host: "example.invalid", pairing: pairing, images: true)
        #expect(RemoteGrant.load(in: directory) == nil)
        try grant.save(in: directory)
        #expect(RemoteGrant.load(in: directory) == grant)
        #expect(throws: (any Error).self) { try grant.save(in: directory) }
        let path = RemoteGrant.file(in: directory).path
        #expect(chmod(path, 0o644) == 0)
        #expect(RemoteGrant.load(in: directory) == nil)
        #expect(RemoteGrant.remove(in: directory))
        #expect(RemoteGrant.load(in: directory) == nil)
        #expect(RemoteGrant.remove(in: directory))
    }
}

@MainActor
private final class GeneratedRoute: RemoteRouting {
    var host: String?
    var port: UInt16?
    var attempts = 0
    var stops = 0
    var held = false

    func start(port: UInt16, changed: @escaping @MainActor (String) -> Void) {
        attempts += 1
        self.port = port
        guard attempts > 1 else {
            changed("Route busy. Check Tailscale and retry.")
            return
        }
        host = "generated.example.ts.net"
        changed("https://generated.example.ts.net:8443/mcp")
    }

    func stop() async -> Bool {
        stops += 1
        while held { try? await Task.sleep(for: .milliseconds(5)) }
        host = nil
        return true
    }
}

@MainActor
private final class GeneratedKeys {
    var values: [UUID: Data] = [:]
    var writable = true
    var readable = true
    var reads = 0
    var beforeRead: (() -> Void)?

    var store: RemoteAuthorizationStore {
        RemoteAuthorizationStore(
            read: { id in
                self.reads += 1
                self.beforeRead?()
                guard self.readable else { throw CocoaError(.fileReadNoPermission) }
                return self.values[id]
            },
            add: { id, data in
                guard self.writable, self.values[id] == nil else { return false }
                self.values[id] = data
                return true
            },
            remove: { self.values[$0] = nil }
        )
    }
}

private func clientRequest(_ header: String) -> HTTPRequest {
    HTTPRequest(
        method: "POST",
        path: "/mcp",
        headers: [
            "host": "generated.example.ts.net:8443", "content-type": "application/json",
            "authorization": header,
        ],
        body: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
    )
}

private func clientStatus(_ header: String, at endpoint: RemoteMCP) async -> Int {
    await endpoint.respond(clientRequest(header)).status
}

private final class UpdateCheck: Sendable {
    private let watching = OSAllocatedUnfairLock(initialState: true)

    func finish() { watching.withLock { $0 = false } }

    var watch: UpdateWatch {
        UpdateWatch(
            watching: { self.watching.withLock { $0 } },
            pause: { try? await Task.sleep(for: .milliseconds(5)) }
        )
    }
}

enum DuringUpdateCheck: CaseIterable {
    case nothing, retry, stop, quit
}

extension RemoteAccessTests {
    @MainActor @Test(arguments: DuringUpdateCheck.allCases)
    func theLinkWaitsForTheUpdateGuardButNothingElseDoes(meanwhile: DuringUpdateCheck) async throws
    {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let directory = fixture.context.dataDirectory
        let (pairing, _) = RemotePairing.create(fullImages: false)
        try RemoteGrant(
            version: 1,
            host: "generated.example.ts.net",
            pairing: pairing,
            images: false
        ).save(in: directory)
        let route = GeneratedRoute()
        let update = UpdateCheck()
        let access = RemoteAccess(
            directory: directory,
            makeRoute: { _ in route },
            keys: GeneratedKeys().store,
            updateWatch: update.watch
        )
        access.update(suspended: false, images: false)
        access.configure(
            queries: {
                RecallQueries(
                    database: fixture.context.database,
                    searcher: ServiceSearch(database: fixture.context.database, engine: nil),
                    control: RecordingControl(dataDirectory: directory),
                    dataDirectory: directory
                )
            },
            available: { true }
        )
        for _ in 0..<2_000 where access.status != RemoteAccess.waitingForUpdate {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(access.status == RemoteAccess.waitingForUpdate)
        #expect(route.attempts == 0)

        switch meanwhile {
        case .nothing: break
        case .retry:
            access.retry()
            for _ in 0..<2_000 where access.stopping {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(!access.stopping)
        case .stop: access.stop()
        case .quit: #expect(await access.shutdown().value)
        }
        #expect(route.attempts == 0)
        update.finish()
        let expected = meanwhile == .nothing || meanwhile == .retry ? 1 : 0
        for _ in 0..<2_000 where route.attempts < expected {
            try await Task.sleep(for: .milliseconds(5))
        }
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(route.attempts == expected)
        #expect(await access.shutdown().value)
    }
}

extension RemoteAccessTests {
    @MainActor @Test func aLinkLeftBehindIsEndedWithoutAPairingAndOnlyOnce() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("left-link-\(UUID())", isDirectory: true)
        let access = RemoteAccess(directory: directory, keys: GeneratedKeys().store)
        let folders = OSAllocatedUnfairLock(initialState: [URL]())
        for _ in 0..<2 {
            access.endLeftover { folder in folders.withLock { $0.append(folder) } }
        }
        for _ in 0..<2_000 where folders.withLock({ $0.isEmpty }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await access.shutdown().value)
        #expect(folders.withLock { $0 } == [directory])
    }

    @MainActor @Test func quittingWaitsUntilALinkLeftBehindIsEnded() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("left-link-\(UUID())", isDirectory: true)
        let access = RemoteAccess(directory: directory, keys: GeneratedKeys().store)
        let ended = OSAllocatedUnfairLock(initialState: false)
        access.endLeftover { _ in
            try? await Task.sleep(for: .milliseconds(300))
            ended.withLock { $0 = true }
        }
        #expect(await access.shutdown().value)
        #expect(ended.withLock { $0 })
    }

    @MainActor @Test func generatedOwnerLifecycle() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let directory = fixture.context.dataDirectory
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let route = GeneratedRoute()
        let keys = GeneratedKeys()
        func launch() -> RemoteAccess {
            let access = RemoteAccess(
                directory: directory,
                makeRoute: { _ in route },
                proposedHost: { "generated.example.ts.net" },
                keys: keys.store,
                clipboard: RemoteClipboard(pasteboard: { board })
            )
            access.update(suspended: false, images: true)
            access.configure(
                queries: {
                    RecallQueries(
                        database: fixture.context.database,
                        searcher: ServiceSearch(database: fixture.context.database, engine: nil),
                        control: RecordingControl(dataDirectory: directory),
                        dataDirectory: directory
                    )
                },
                available: { true }
            )
            return access
        }
        func waitFor(_ condition: () -> Bool) async throws {
            for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
            try #require(condition())
        }
        func render(_ access: RemoteAccess, _ name: String) throws {
            guard let folder = ProcessInfo.processInfo.environment["RECALL_REMOTE_RENDER_DIR"]
            else { return }
            let host = NSHostingView(
                rootView: RemoteAccessView(access: access).background(
                    Color(nsColor: .windowBackgroundColor)
                )
            )
            host.frame = NSRect(x: 0, y: 0, width: 540, height: 700)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
        let first = launch()
        #expect(route.attempts == 0)
        try render(first, "01-setup")
        await first.checkRoute()?.value
        let proposed = try #require(first.server)
        #expect(proposed.url == "https://generated.example.ts.net:8443/mcp")
        try render(first, "01b-proposed")
        keys.writable = false
        first.pair(images: true, full: false)
        #expect(first.grant == nil)
        #expect(first.status.contains("Keychain"))
        #expect(route.attempts == 0)
        keys.writable = true
        await first.checkRoute()?.value
        first.pair(images: true, full: false)
        try await waitFor { route.attempts == 1 }
        let failed = first.server
        #expect(failed == nil)
        try render(first, "02-recovery")
        first.retry()
        let retrying = first.server
        #expect(retrying == nil)
        try await waitFor { route.attempts == 2 }
        let ready = first.server
        #expect(ready == proposed)
        try render(first, "03-ready")
        first.copyURL(proposed)
        #expect(board.string(forType: .string) == proposed.url)
        let id = try #require(first.grant?.pairing.id)
        let panel = try SetupPanel(first, frame: "first-ready")
        try #require(panel.press("Copy Authorization"))
        let copied = board.changeCount
        #expect(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
        let clientA = try #require(board.string(forType: .string))
        let initial = try #require(first.endpoint)
        let result = await clientStatus(clientA, at: initial)
        #expect(result == 200)
        try render(first, "04-copied")
        panel.leave()
        #expect(panel.controller.window != nil && panel.settings.page == nil)
        let reopened = try SetupPanel(first, frame: "first-reopened")
        try #require(reopened.press("Copy Authorization"))
        #expect(board.changeCount != copied)
        let repeated = board.changeCount
        first.copyURL(proposed)
        #expect(board.changeCount == repeated)
        first.update(suspended: true, images: true)
        first.copyAuthorization(for: id)
        #expect(first.server == nil)
        #expect(board.types?.isEmpty != false)
        let blocked = await clientStatus(clientA, at: initial)
        #expect(blocked == 503)
        try render(first, "05-paused")
        let saved = try #require(first.grant)
        route.held = true
        first.retry()
        try await waitFor { route.stops == 2 }
        let closing = first.shutdown()
        route.held = false
        #expect(await closing.value)
        await Task.yield()
        #expect(route.attempts == 2)
        let previousReads = keys.reads
        let second = launch()
        try await waitFor { route.attempts == 3 }
        #expect(second.grant == saved)
        #expect(second.server == proposed)
        #expect(keys.reads == previousReads)
        try render(second, "06-returning")
        let returning = try SetupPanel(second, frame: "second-ready")
        try #require(returning.press("Copy Authorization"))
        let clientB = try #require(board.string(forType: .string))
        let same = clientA == clientB
        #expect(same)
        try render(second, "06b-copied-again")
        let restarted = try #require(second.endpoint)
        for header in [clientA, clientB] {
            let code = await clientStatus(header, at: restarted)
            #expect(code == 200)
        }
        second.stop()
        #expect(keys.values.isEmpty)
        for header in [clientA, clientB] {
            let code = await clientStatus(header, at: restarted)
            #expect(code == 401)
        }
        #expect(second.server == nil)
        try await waitFor { !second.stopping }
        #expect(route.stops == 3)
        #expect(RemoteGrant.load(in: directory) == nil)
        try render(second, "07-stopped")

        let (original, token) = RemotePairing.create(fullImages: true)
        let legacy = RemoteGrant(
            version: 1,
            host: "generated.example.ts.net",
            pairing: original,
            images: true
        )
        try legacy.save(in: directory)
        let upgraded = launch()
        try await waitFor { upgraded.ready }
        let live = try #require(upgraded.endpoint)
        let existing = "Bearer " + token
        var setup = clientRequest(existing)
        setup.body = Data(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
                .utf8
        )
        let initialized = await live.respond(setup)
        let session = try #require(initialized.headers["Mcp-Session-Id"])
        var ongoing = clientRequest(existing)
        ongoing.headers["mcp-session-id"] = session
        let before = await live.respond(ongoing)
        #expect(before.status == 200)
        let unchanged = board.changeCount
        keys.readable = false
        upgraded.copyAuthorization(for: id)
        #expect(board.changeCount == unchanged)
        upgraded.copyAuthorization(for: original.id)
        #expect(board.changeCount == unchanged)
        #expect(keys.values.isEmpty)
        #expect(RemoteGrant.load(in: directory) == legacy)
        #expect(upgraded.copyStatus.contains("Keychain"))
        upgraded.copyURL(proposed)
        #expect(board.string(forType: .string) == proposed.url)
        keys.readable = true
        let legacyPanel = try SetupPanel(upgraded, frame: "legacy-ready")
        try #require(legacyPanel.press("Copy Authorization"))
        let additional = try #require(board.string(forType: .string))
        let distinct = additional != existing
        #expect(distinct)
        let updated = try #require(RemoteGrant.load(in: directory))
        #expect(updated.pairing == original)
        let bytes = try Data(contentsOf: RemoteGrant.file(in: directory))
        let metadata = try JSONSerialization.data(
            withJSONObject: JSONSerialization.jsonObject(with: bytes),
            options: .withoutEscapingSlashes
        )
        let containsSecret = [additional, existing].contains {
            metadata.range(of: Data($0.dropFirst(7).utf8)) != nil
        }
        #expect(!containsSecret)
        let after = await live.respond(ongoing)
        #expect(after.status == 200)
        #expect(before.delivery?.allowed() == true)
        for header in [existing, additional] {
            let code = await clientStatus(header, at: live)
            #expect(code == 200)
        }
        #expect(await upgraded.shutdown().value)
        keys.readable = false
        let restored = launch()
        try await waitFor { restored.ready }
        let endpoint = try #require(restored.endpoint)
        let version = board.changeCount
        restored.copyAuthorization(for: original.id)
        #expect(board.changeCount == version)
        #expect(restored.copyStatus.contains("Keychain"))
        for header in [existing, additional] {
            let code = await clientStatus(header, at: endpoint)
            #expect(code == 200)
        }
        keys.readable = true
        keys.beforeRead = { restored.update(suspended: true, images: true) }
        restored.copyAuthorization(for: original.id)
        #expect(board.changeCount == version)
        keys.beforeRead = nil
        restored.update(suspended: false, images: true)
        restored.copyAuthorization(for: original.id)
        let retained = board.string(forType: .string) == additional
        #expect(retained)
        restored.stop()
        for header in [existing, additional] {
            let code = await clientStatus(header, at: endpoint)
            #expect(code == 401)
        }
        try await waitFor { !restored.stopping }
        #expect(keys.values.isEmpty)
        #expect(RemoteGrant.load(in: directory) == nil)
    }
}

extension RemoteAccessTests {
    @MainActor @Test func quitRetriesFailedPairingRemoval() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString
        )
        let blocked = RemoteGrant.file(in: directory)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let access = RemoteAccess(directory: directory)
        access.stop()
        #expect(access.invalid)
        #expect(await access.shutdown().value == false)
        try FileManager.default.removeItem(at: blocked)
        #expect(await access.shutdown().value)
    }
}

extension RemoteAccessTests {
    @Test func remoteNeedsCurrentSessionEvidence() {
        #expect(!RemoteAccess.permits(.unknown, calibrated: true))
        #expect(RemoteAccess.permits(.unlocked, calibrated: false))
        var probe = SessionProbe.unlocked
        probe.screenLocked = nil
        #expect(!RemoteAccess.permits(probe, calibrated: false))
        #expect(RemoteAccess.permits(probe, calibrated: true))
        probe.displayAsleep = true
        #expect(!RemoteAccess.permits(probe, calibrated: true))
        probe.displayAsleep = false
        probe.screenLocked = true
        #expect(!RemoteAccess.permits(probe, calibrated: true))
        probe.screenLocked = false
        probe.onConsole = false
        #expect(!RemoteAccess.permits(probe, calibrated: true))
    }

    @Test func failedQuitCannotReportRecording() {
        var state = MenuState()
        state.lastTick = .recording
        state.quitCleanupPending = true
        #expect(state.phase != .recording)
        #expect(state.menuStatus.contains("Recording Stopped"))
        #expect(MenuModel.entries(for: state).count == 3)
    }
}

extension RemoteAccessTests {
    @MainActor @Test func aRunningLinkIsUntouchedByLeavingClosingAndReopening() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let directory = fixture.context.dataDirectory
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let route = GeneratedRoute()
        route.attempts = 1
        let keys = GeneratedKeys()
        let access = RemoteAccess(
            directory: directory,
            makeRoute: { _ in route },
            proposedHost: { "generated.example.ts.net" },
            keys: keys.store,
            clipboard: RemoteClipboard(pasteboard: { board })
        )
        access.update(suspended: false, images: false)
        access.configure(
            queries: {
                RecallQueries(
                    database: fixture.context.database,
                    searcher: ServiceSearch(database: fixture.context.database, engine: nil),
                    control: RecordingControl(dataDirectory: directory),
                    dataDirectory: directory
                )
            },
            available: { true }
        )
        await access.checkRoute()?.value
        access.pair(images: false, full: false)
        for _ in 0..<500 where !access.ready { try await Task.sleep(for: .milliseconds(10)) }
        try #require(access.ready)
        access.copyAuthorization(for: try #require(access.grant?.pairing.id))
        let header = try #require(board.string(forType: .string))
        let endpoint = try #require(access.endpoint)
        let grant = access.grant
        let saved = try Data(contentsOf: RemoteGrant.file(in: directory))
        let stored = keys.values
        let copied = board.changeCount

        func unchanged(_ step: String) async throws {
            #expect(access.endpoint === endpoint, "\(step)")
            #expect(access.grant == grant && access.ready && !access.stopping, "\(step)")
            #expect(route.attempts == 2 && route.stops == 0, "\(step)")
            #expect(try Data(contentsOf: RemoteGrant.file(in: directory)) == saved, "\(step)")
            #expect(keys.values == stored && board.changeCount == copied, "\(step)")
            #expect(await clientStatus(header, at: endpoint) == 200, "\(step)")
        }
        for step in ["back", "command-w", "section", "search", "click away", "close"] {
            let (panel, settings) = try SetupPanel.open(access)
            let window = try #require(panel.window)
            #expect(settings.page == .remoteMCP)
            switch step {
            case "back": settings.closePage()
            case "command-w": #expect(panel.handle(13, .command))
            case "section": settings.section = .general
            case "search": panel.model?.returnToSearch()
            case "click away":
                panel.windowDidResignKey(
                    Notification(name: NSWindow.didResignKeyNotification, object: window)
                )
                #expect(settings.page == .remoteMCP)
            default: panel.dismiss()
            }
            #expect((panel.window != nil) == (step != "close"), "\(step)")
            #expect((panel.window === window) == (step == "click away"), "\(step)")
            try await unchanged(step)
            panel.dismiss()
            try await unchanged(step + ", then closed")
        }

        let (panel, settings) = try SetupPanel.open(access)
        var away = MenuState()
        away.isAway = true
        access.update(suspended: true, images: false)
        panel.update(away, away: true, search: nil)
        #expect(panel.window == nil && settings.page == nil)
        #expect(board.types?.isEmpty != false)
        #expect(await clientStatus(header, at: endpoint) == 503)
        access.update(suspended: false, images: false)
        #expect(await clientStatus(header, at: endpoint) == 200)
        #expect(access.endpoint === endpoint && access.grant == grant && route.stops == 0)

        let last = try SetupPanel(access, frame: "page-ready")
        try #require(last.press("Stop and Revoke"))
        #expect(await clientStatus(header, at: endpoint) == 401)
        for _ in 0..<500 where access.stopping { try await Task.sleep(for: .milliseconds(10)) }
        #expect(RemoteGrant.load(in: directory) == nil && keys.values.isEmpty)
        last.controller.dismiss()
    }
}
