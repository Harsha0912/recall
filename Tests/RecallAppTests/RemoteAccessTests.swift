import AppKit
import RecallKit
import SwiftUI
import Foundation
import RecallServer
import Testing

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

extension RemoteAccessTests {
    @MainActor @Test func generatedOwnerLifecycle() async throws {
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        let directory = fixture.context.dataDirectory
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let route = GeneratedRoute()
        func launch() -> RemoteAccess {
            let access = RemoteAccess(
                directory: directory,
                makeRoute: { _ in route },
                proposedHost: { "generated.example.ts.net" },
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
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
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
        let offered = first.canCopy
        #expect(offered)
        first.copyAuthorization()
        let copied = board.changeCount
        #expect(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
        let consumed = !first.canCopy
        #expect(consumed)
        first.copyAuthorization()
        first.copyURL(proposed)
        #expect(board.changeCount == copied)
        try render(first, "04-copied")
        first.update(suspended: true, images: true)
        #expect(first.server == nil)
        #expect(board.types?.isEmpty != false)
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
        let second = launch()
        try await waitFor { route.attempts == 3 }
        #expect(second.grant == saved)
        #expect(second.server == proposed)
        #expect(!second.canCopy)
        try render(second, "06-returning")
        second.stop()
        #expect(second.server == nil)
        try await waitFor { !second.stopping }
        #expect(route.stops == 3)
        #expect(RemoteGrant.load(in: directory) == nil)
        try render(second, "07-stopped")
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
