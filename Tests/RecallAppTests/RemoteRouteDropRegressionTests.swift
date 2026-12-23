import AppKit
import Foundation
import RecallKit
import RecallProcessTestSupport
import Testing

@testable import RecallApp
@testable import RecallServer

@MainActor
private final class DroppingRoute: RemoteRouting {
    static let name = "generated.example.ts.net"
    private(set) var host: String?
    private var changed: (@MainActor (String) -> Void)?

    func start(port: UInt16, changed: @escaping @MainActor (String) -> Void) {
        self.changed = changed
        move(to: Self.name, saying: "Ready")
    }

    func move(to host: String?, saying message: String) {
        self.host = host
        changed?(message)
    }

    func stop() async -> Bool {
        host = nil
        return true
    }
}

@MainActor
private final class HeldKeys {
    private var values: [UUID: Data] = [:]

    var store: RemoteAuthorizationStore {
        RemoteAuthorizationStore(
            read: { self.values[$0] },
            add: { id, data in
                self.values[id] = data
                return true
            },
            remove: { self.values[$0] = nil }
        )
    }
}

@MainActor @Test(.timeLimit(.minutes(10)))
func aDroppedRemoteRouteClearsWhatWasCopiedAndNamesTheProblem() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let directory = fixture.context.dataDirectory
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let route = DroppingRoute()
    let access = RemoteAccess(
        directory: directory,
        makeRoute: { _ in route },
        proposedHost: { DroppingRoute.name },
        keys: HeldKeys().store,
        clipboard: RemoteClipboard(
            pasteboard: { board },
            feedbackLifetime: .seconds(86_400),
            authorizationLifetime: .seconds(86_400)
        )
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
    try await waitUntil("the remote route to start") {
        access.ready || access.status != "Starting…"
    }
    try #require(access.ready)
    let pairing = try #require(access.grant?.pairing.id)

    access.copyAuthorization(for: pairing)
    #expect(board.string(forType: .string)?.hasPrefix("Bearer ") == true)
    #expect(!access.copyStatus.isEmpty)
    route.move(to: nil, saying: "Route lost")
    #expect(board.string(forType: .string) == nil)
    #expect(access.copyStatus.isEmpty)
    #expect(access.status == "Route lost" && access.server == nil)

    route.move(to: DroppingRoute.name, saying: "Ready")
    let server = try #require(access.server)
    access.copyURL(server)
    #expect(access.urlStatus.contains("URL copied"))
    route.move(to: "other.example.ts.net", saying: "Ready")
    #expect(access.urlStatus.isEmpty)
    #expect(access.status == FunnelProblem.differentHost.message && access.server == nil)

    #expect(await access.shutdown().value)
}
