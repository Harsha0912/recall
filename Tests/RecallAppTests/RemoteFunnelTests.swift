import Foundation
import Testing
import os

@testable import RecallApp

private let connected = """
    {
      "BackendState":"Running",
      "Self":{"DNSName":"desk.example.ts.net.","Online":true,
        "CapMap":{"https":null,"funnel":null,"https://tailscale.com/cap/funnel-ports?ports=443,8443,10000":null}},
      "CertDomains":["desk.example.ts.net"]
    }
    """

private func routes(_ contents: String) throws -> FunnelMap {
    try JSONDecoder().decode(FunnelMap.self, from: Data(contents.utf8))
}

private let existing = #"{"TCP":{"443":{"HTTPS":true}}}"#
private let serving = """
    {
      "TCP":{"443":{"HTTPS":true}},
      "Foreground":{"owner":{
        "TCP":{"8443":{"HTTPS":true}},
        "Web":{"desk.example.ts.net:8443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:55001"}}}},
        "AllowFunnel":{"desk.example.ts.net:8443":true}
      }}
    }
    """

@Test
func funnelRequiresActiveHTTPSAndPermissionForTheSpecificPort() throws {
    let address = try FunnelAddress(status: Data(connected.utf8), port: 55001)
    #expect(address.url == "https://desk.example.ts.net:8443/mcp")
    #expect(address.target == "http://127.0.0.1:55001")
    for (from, to) in [
        ("Running", "NeedsLogin"), ("true", "false"), ("desk.example.ts.net", "wrong.test"),
        ("desk.example.ts.net", "desk.t.reseller.ts.net"), ("443,8443,10000", "443,18443"),
        ("CertDomains", "other"), ("\"funnel\"", "\"replaced\""),
        ("\"Online\":true", "\"Online\":true,\"Expired\":true"),
    ] {
        let status = Data(connected.replacingOccurrences(of: from, with: to).utf8)
        #expect(throws: FunnelProblem.self) { try FunnelAddress(status: status, port: 55001) }
    }
}

@Test
func funnelDistinguishesAnOwnedRouteFromAnotherService() throws {
    let link = try FunnelAddress(status: Data(connected.utf8), port: 55001)
    #expect(try routes(existing).free)
    #expect(try routes(serving).owner(of: link) == "owner")
    for unavailable in [
        serving,
        #"{"TCP":{"8443":{}}}"#,
        #"{"Services":{"svc:other":{"TCP":{"8443":{}}}}}"#,
        #"{"Foreground":{"temp":{"Web":{"desk.example.ts.net:8443":{}}}}}"#,
        #"{"AllowFunnel":{"other.example.ts.net:8443":false}}"#,
    ] {
        #expect(try !routes(unavailable).free)
    }
    for (from, to) in [
        ("55001", "55111"), ("127.0.0.1", "192.0.2.1"), ("desk.", "other."),
        ("\"/\"", "\"/unrelated\""), ("true", "false"), ("\"owner\"", "\"\""),
    ] {
        let map = try routes(serving.replacingOccurrences(of: from, with: to))
        #expect(map.owner(of: link) == nil)
    }
}

private final class LinkDouble: FunnelLifetime {
    struct State {
        var running = false
        var opened = 0
        var closed = 0
        var unavailable = false
        var conflict = false
        var drift = false
        var replaced = false
        var rename = false
        var left = false
        var cleared = 0
    }

    let record = OSAllocatedUnfairLock(initialState: State())
    var running: Bool { record.withLock { $0.running } }

    func close() {
        record.withLock {
            if $0.running { $0.closed += 1 }
            $0.running = false
        }
    }

    func driver() -> FunnelDriver {
        FunnelDriver(
            status: { [record] in
                let renamed = record.withLock { $0.rename }
                let value =
                    renamed
                    ? connected.replacingOccurrences(of: "desk.", with: "other.") : connected
                return Data(value.utf8)
            },
            routes: { [record] in
                let value = record.withLock { $0 }
                if value.unavailable { throw FunnelProblem.offline }
                if value.replaced {
                    return try routes(serving.replacingOccurrences(of: "55001", with: "55222"))
                }
                if value.conflict { return try routes(serving) }
                if value.running && value.drift {
                    return try routes(
                        serving.replacingOccurrences(of: "owner", with: "replacement")
                    )
                }
                return try routes(value.running || value.left ? serving : existing)
            },
            launch: { [self] port in
                guard port == 55001 else { throw FunnelProblem.changed }
                record.withLock {
                    $0.opened += 1
                    $0.running = true
                }
                return self
            },
            retry: .milliseconds(20),
            check: .milliseconds(10),
            startup: .milliseconds(2),
            shutdown: .milliseconds(2),
            endLeftover: { [record] in
                record.withLock {
                    guard !$0.running, $0.left else { return }
                    $0.left = false
                    $0.cleared += 1
                }
            }
        )
    }
}

@MainActor
private func eventuallyFunnel(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<400 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

@MainActor @Test
func funnelWaitsForTheOwnerAndRecoversAfterDisconnect() async {
    let fixture = LinkDouble()
    fixture.record.withLock { $0.conflict = true }
    let link = RemoteFunnel(driver: fixture.driver())
    var messages: [String] = []
    link.start(port: 55001) { messages.append($0) }
    #expect(await eventuallyFunnel { messages.contains(FunnelProblem.occupied.message) })
    #expect(link.host == nil && !fixture.running)
    #expect(fixture.record.withLock { $0.opened } == 0)
    fixture.record.withLock { $0.conflict = false }
    #expect(await eventuallyFunnel { link.host != nil })
    #expect(messages.last == "https://desk.example.ts.net:8443/mcp")
    fixture.close()
    #expect(
        await eventuallyFunnel { fixture.record.withLock { $0.opened } == 2 && link.host != nil }
    )
    #expect(await link.stop())
    #expect(link.host == nil && !fixture.running)
    #expect(fixture.record.withLock { $0.closed } == 2)
}

@MainActor @Test
func funnelHoldsTheTargetUntilRemovalIsConfirmed() async {
    let fixture = LinkDouble()
    let link = RemoteFunnel(driver: fixture.driver())
    link.start(port: 55001) { _ in }
    #expect(await eventuallyFunnel { link.host != nil })
    fixture.record.withLock { $0.unavailable = true }
    #expect(await !link.stop())
    #expect(link.host == nil && !fixture.running)
    link.start(port: 55001) { _ in }
    fixture.record.withLock { $0.unavailable = false }
    #expect(await link.stop())
    #expect(fixture.record.withLock { $0.opened } == 1)
}

@MainActor @Test
func funnelRejectsChangedOwnershipAndClearsThePublishedHost() async {
    let fixture = LinkDouble()
    let link = RemoteFunnel(driver: fixture.driver())
    var alerted = false
    link.start(port: 55001) { text in
        if text == FunnelProblem.changed.message && link.host == nil { alerted = true }
    }
    #expect(await eventuallyFunnel { link.host != nil })
    fixture.record.withLock { $0.drift = true }
    #expect(await eventuallyFunnel { alerted })
    #expect(await link.stop())
    #expect(!fixture.running && link.host == nil)
}

@MainActor @Test
func funnelStopDuringPreflightDoesNotPublish() async {
    let fixture = LinkDouble()
    let entered = OSAllocatedUnfairLock(initialState: false)
    var driver = fixture.driver()
    driver.status = {
        entered.withLock { $0 = true }
        do { try await Task.sleep(for: .seconds(3)) } catch {}
        return Data(connected.utf8)
    }
    let link = RemoteFunnel(driver: driver)
    link.start(port: 55001) { _ in Issue.record("Unexpected link status") }
    #expect(await eventuallyFunnel { entered.withLock { $0 } })
    #expect(await link.stop())
    #expect(fixture.record.withLock { $0.opened } == 0)
    #expect(link.host == nil)
}

@MainActor @Test
func funnelDoesNotPublishAtADifferentAddressOnRelaunchOrWhileRunning() async {
    let fixture = LinkDouble()
    let link = RemoteFunnel(expectedHost: "desk.example.ts.net", driver: fixture.driver())
    var messages: [String] = []
    fixture.record.withLock { $0.rename = true }
    link.start(port: 55001) { messages.append($0) }
    #expect(await eventuallyFunnel { messages.contains(FunnelProblem.differentHost.message) })
    #expect(fixture.record.withLock { $0.opened == 0 })
    #expect(link.host == nil)
    fixture.record.withLock { $0.rename = false }
    #expect(await eventuallyFunnel { link.host == "desk.example.ts.net" })
    messages.removeAll()
    fixture.record.withLock { $0.rename = true }
    #expect(await eventuallyFunnel { messages.contains(FunnelProblem.differentHost.message) })
    #expect(link.host == nil && !fixture.running)
    #expect(await link.stop())
}

@MainActor @Test
func unrelatedReplacementDoesNotKeepTheRevokedTargetReserved() async {
    let fixture = LinkDouble()
    let link = RemoteFunnel(driver: fixture.driver())
    link.start(port: 55001) { _ in }
    #expect(await eventuallyFunnel { link.host != nil })
    fixture.record.withLock { $0.replaced = true }
    #expect(await link.stop())
    #expect(link.host == nil && !fixture.running)
    #expect(fixture.record.withLock { $0.closed == 1 && $0.replaced })
}

@MainActor @Test
func staleMappingKeepsALocalReservationUntilItClears() async {
    let fixture = LinkDouble()
    let link = RemoteFunnel(driver: fixture.driver())
    link.start(port: 55001) { _ in }
    #expect(await eventuallyFunnel { link.host != nil })
    fixture.record.withLock { $0.conflict = true }
    #expect(await !link.stop())
    #expect(link.host == nil && !fixture.running)
    fixture.record.withLock { $0.conflict = false }
    #expect(await link.stop())
}

@MainActor @Test
func aRouteLeftBehindByAKilledLinkIsEndedAndTheLinkComesBack() async {
    let fixture = LinkDouble()
    let link = RemoteFunnel(driver: fixture.driver())
    link.start(port: 55001) { _ in }
    #expect(await eventuallyFunnel { link.host != nil })
    fixture.record.withLock {
        $0.running = false
        $0.left = true
    }
    #expect(
        await eventuallyFunnel { fixture.record.withLock { $0.opened } == 2 && link.host != nil }
    )
    #expect(fixture.record.withLock { $0.cleared } == 1)
    #expect(await link.stop())
}

@MainActor @Test
func stoppingEndsARouteLeftBehindByAKilledLink() async {
    let fixture = LinkDouble()
    var driver = fixture.driver()
    driver.check = .seconds(600)
    let link = RemoteFunnel(driver: driver)
    link.start(port: 55001) { _ in }
    #expect(await eventuallyFunnel { link.host != nil })
    fixture.record.withLock {
        $0.running = false
        $0.left = true
    }
    #expect(await link.stop())
    #expect(fixture.record.withLock { $0.cleared == 1 && $0.opened == 1 })
}

@MainActor @Test
func aRouteLeftBehindBeforeTheStartIsEndedFirst() async {
    let fixture = LinkDouble()
    fixture.record.withLock { $0.left = true }
    let link = RemoteFunnel(driver: fixture.driver())
    var messages: [String] = []
    link.start(port: 55001) { messages.append($0) }
    #expect(await eventuallyFunnel { link.host != nil })
    #expect(!messages.contains(FunnelProblem.occupied.message))
    #expect(fixture.record.withLock { $0.cleared } == 1)
    #expect(await link.stop())
}

@Test
func foregroundSupervisorComparesExecutablePathsFromTheSameSource() {
    #expect(FunnelDriver.sameExecutable(as: getpid()))
    #expect(!FunnelDriver.sameExecutable(as: -1))
    #expect(!FunnelDriver.sameExecutable(as: 1))
}
