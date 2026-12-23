import Foundation
import RecallProcessTestSupport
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
                return try routes(value.running ? serving : existing)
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
            shutdown: .milliseconds(2)
        )
    }
}

@MainActor @Test
func funnelWaitsForTheOwnerAndRecoversAfterDisconnect() async throws {
    let fixture = LinkDouble()
    fixture.record.withLock { $0.conflict = true }
    let link = RemoteFunnel(driver: fixture.driver())
    var messages: [String] = []
    link.start(port: 55001) { messages.append($0) }
    try await waitUntil("the busy address to be reported") {
        messages.contains(FunnelProblem.occupied.message)
    }
    #expect(link.host == nil && !fixture.running)
    #expect(fixture.record.withLock { $0.opened } == 0)
    fixture.record.withLock { $0.conflict = false }
    try await waitUntil("the address") { link.host != nil }
    #expect(messages.last == "https://desk.example.ts.net:8443/mcp")
    fixture.close()
    try await waitUntil("the second address") {
        fixture.record.withLock { $0.opened } == 2 && link.host != nil
    }
    #expect(await link.stop())
    #expect(link.host == nil && !fixture.running)
    #expect(fixture.record.withLock { $0.closed } == 2)
}

@MainActor @Test
func funnelHoldsTheTargetUntilRemovalIsConfirmed() async throws {
    let fixture = LinkDouble()
    let link = RemoteFunnel(driver: fixture.driver())
    link.start(port: 55001) { _ in }
    try await waitUntil("the address") { link.host != nil }
    fixture.record.withLock { $0.unavailable = true }
    #expect(await !link.stop())
    #expect(link.host == nil && !fixture.running)
    link.start(port: 55001) { _ in }
    fixture.record.withLock { $0.unavailable = false }
    #expect(await link.stop())
    #expect(fixture.record.withLock { $0.opened } == 1)
}

@MainActor @Test
func funnelRejectsChangedOwnershipAndClearsThePublishedHost() async throws {
    let fixture = LinkDouble()
    let link = RemoteFunnel(driver: fixture.driver())
    var alerted = false
    link.start(port: 55001) { text in
        if text == FunnelProblem.changed.message && link.host == nil { alerted = true }
    }
    try await waitUntil("the address") { link.host != nil }
    fixture.record.withLock { $0.drift = true }
    try await waitUntil("the changed owner to be reported") { alerted }
    #expect(await link.stop())
    #expect(!fixture.running && link.host == nil)
}

@MainActor @Test
func funnelStopDuringPreflightDoesNotPublish() async throws {
    let fixture = LinkDouble()
    let entered = OSAllocatedUnfairLock(initialState: false)
    var driver = fixture.driver()
    driver.status = {
        entered.withLock { $0 = true }
        do { try await Task.sleep(for: .seconds(longestWait)) } catch {}
        return Data(connected.utf8)
    }
    let link = RemoteFunnel(driver: driver)
    link.start(port: 55001) { _ in Issue.record("Unexpected link status") }
    try await waitUntil("the first check to begin") { entered.withLock { $0 } }
    #expect(await link.stop())
    #expect(fixture.record.withLock { $0.opened } == 0)
    #expect(link.host == nil)
}

@MainActor @Test
func funnelDoesNotPublishAtADifferentAddressOnRelaunchOrWhileRunning() async throws {
    let fixture = LinkDouble()
    let link = RemoteFunnel(expectedHost: "desk.example.ts.net", driver: fixture.driver())
    var messages: [String] = []
    fixture.record.withLock { $0.rename = true }
    link.start(port: 55001) { messages.append($0) }
    try await waitUntil("the other address to be reported") {
        messages.contains(FunnelProblem.differentHost.message)
    }
    #expect(fixture.record.withLock { $0.opened == 0 })
    #expect(link.host == nil)
    fixture.record.withLock { $0.rename = false }
    try await waitUntil("the address") { link.host == "desk.example.ts.net" }
    messages.removeAll()
    fixture.record.withLock { $0.rename = true }
    try await waitUntil("the other address to be reported") {
        messages.contains(FunnelProblem.differentHost.message)
    }
    #expect(link.host == nil && !fixture.running)
    #expect(await link.stop())
}

@MainActor @Test
func unrelatedReplacementDoesNotKeepTheRevokedTargetReserved() async throws {
    let fixture = LinkDouble()
    let link = RemoteFunnel(driver: fixture.driver())
    link.start(port: 55001) { _ in }
    try await waitUntil("the address") { link.host != nil }
    fixture.record.withLock { $0.replaced = true }
    #expect(await link.stop())
    #expect(link.host == nil && !fixture.running)
    #expect(fixture.record.withLock { $0.closed == 1 && $0.replaced })
}

@MainActor @Test
func staleMappingKeepsALocalReservationUntilItClears() async throws {
    let fixture = LinkDouble()
    let link = RemoteFunnel(driver: fixture.driver())
    link.start(port: 55001) { _ in }
    try await waitUntil("the address") { link.host != nil }
    fixture.record.withLock { $0.conflict = true }
    #expect(await !link.stop())
    #expect(link.host == nil && !fixture.running)
    fixture.record.withLock { $0.conflict = false }
    #expect(await link.stop())
}

@Test
func foregroundSupervisorComparesExecutablePathsFromTheSameSource() {
    #expect(FunnelDriver.sameExecutable(as: getpid()))
    #expect(!FunnelDriver.sameExecutable(as: -1))
    #expect(!FunnelDriver.sameExecutable(as: 1))
}
