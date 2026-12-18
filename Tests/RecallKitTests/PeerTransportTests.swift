import Darwin
import Foundation
import Security
import Testing
import os

@testable import RecallKit

private final class EchoSession: PeerSession {
    let id: UUID
    let listed: @Sendable (UUID) -> Bool
    let ends = OSAllocatedUnfairLock(initialState: [Bool]())
    let cancelled = OSAllocatedUnfairLock(initialState: [Int]())
    let releases = OSAllocatedUnfairLock(initialState: [Int: [PeerRelease]]())

    init(id: UUID, listed: @escaping @Sendable (UUID) -> Bool) {
        self.id = id
        self.listed = listed
    }

    var endCount: Int { ends.withLock { $0.count } }

    func handle(_ message: Data) async -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: message) as? [String: Any],
            let id = object["id"] as? Int
        else { return nil }
        let method = object["method"] as? String ?? ""
        if method == "wait" || method == "quiet" {
            try? await Task.sleep(for: .seconds(30))
            if Task.isCancelled {
                cancelled.withLock { $0.append(id) }
                if method == "quiet" { return nil }
                return try? JSONSerialization.data(
                    withJSONObject: ["id": id, "result": "cancelled"],
                    options: .sortedKeys
                )
            }
        }
        let result = method == "big" ? String(repeating: "x", count: 4 << 20) : method
        return try? JSONSerialization.data(
            withJSONObject: ["id": id, "result": result],
            options: .sortedKeys
        )
    }

    func released(_ request: Data, _ release: PeerRelease) {
        guard let object = try? JSONSerialization.jsonObject(with: request) as? [String: Any],
            let id = object["id"] as? Int
        else { return }
        releases.withLock { $0[id, default: []].append(release) }
    }

    func ended() {
        let stillListed = listed(id)
        ends.withLock { $0.append(stillListed) }
    }
}

private final class App: Sendable {
    let data: URL
    let listener: PeerListener
    let admissions = OSAllocatedUnfairLock(initialState: [PeerAdmission]())
    let sessions = OSAllocatedUnfairLock(initialState: [UUID: EchoSession]())
    let arrived = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)

    init(data: URL, policy: PeerPolicy, hold: Bool = false) throws {
        self.data = data
        let admissions = admissions
        let sessions = sessions
        let arrived = arrived
        let release = release
        let current = OSAllocatedUnfairLock<PeerListener?>(initialState: nil)
        listener = try PeerListener(dataDirectory: data, policy: policy) { admission in
            let session = EchoSession(id: admission.session) { id in
                current.withLock { $0?.sessions.contains(id) ?? false }
            }
            admissions.withLock { $0.append(admission) }
            sessions.withLock { $0[admission.session] = session }
            if hold {
                arrived.signal()
                release.wait()
            }
            return session
        }
        let listener = listener
        current.withLock { $0 = listener }
    }

    func session(_ admission: PeerAdmission) -> EchoSession? {
        sessions.withLock { $0[admission.session] }
    }

    func waitForEnd(_ admission: PeerAdmission) -> Int {
        for _ in 0..<200 {
            if let ends = session(admission)?.endCount, ends > 0 { return ends }
            usleep(10_000)
        }
        return 0
    }

    func waitForRelease(_ admission: PeerAdmission, id: Int) -> [PeerRelease] {
        for _ in 0..<500 {
            if session(admission)?.releases.withLock({ $0[id]?.isEmpty == false }) == true {
                usleep(100_000)
                return session(admission)?.releases.withLock { $0[id] } ?? []
            }
            usleep(10_000)
        }
        return []
    }

    func waitForSessions(_ expected: Set<UUID>) -> Bool {
        for _ in 0..<200 {
            if listener.sessions == expected { return true }
            usleep(10_000)
        }
        return false
    }
}

private final class Relay {
    let input: Int32
    private let output: Int32
    private let lines: PeerLines
    private let result = OSAllocatedUnfairLock<PeerRelayEnd?>(initialState: nil)
    private let finished = DispatchSemaphore(value: 0)

    init(data: URL, registration: UUID? = nil, policy: PeerPolicy) {
        var toRelay: [Int32] = [-1, -1]
        var fromRelay: [Int32] = [-1, -1]
        _ = pipe(&toRelay)
        _ = pipe(&fromRelay)
        _ = fcntl(toRelay[1], F_SETNOSIGPIPE, 1)
        _ = fcntl(fromRelay[1], F_SETNOSIGPIPE, 1)
        input = toRelay[1]
        output = fromRelay[0]
        lines = PeerLines(fd: fromRelay[0])
        let (relayInput, relayOutput) = (toRelay[0], fromRelay[1])
        let result = result
        let finished = finished
        Thread.detachNewThread {
            let end = PeerRelay.run(
                dataDirectory: data,
                registration: registration,
                policy: policy,
                input: relayInput,
                output: relayOutput
            )
            Darwin.close(relayOutput)
            if case .refused = end { Darwin.close(relayInput) }
            result.withLock { $0 = end }
            finished.signal()
        }
    }

    func send(_ text: String) {
        _ = PeerSocket.send(input, Data((text + "\n").utf8))
    }

    func reply() -> [String: Any]? {
        if !lines.buffer.contains(0x0A) {
            var watched = pollfd(fd: output, events: Int16(POLLIN), revents: 0)
            guard poll(&watched, 1, 10_000) > 0 else { return nil }
        }
        guard let line = lines.next() else { return nil }
        return try? JSONSerialization.jsonObject(with: line) as? [String: Any]
    }

    func end() -> PeerRelayEnd? {
        guard finished.wait(timeout: .now() + 10) == .success else { return nil }
        return result.withLock { $0 }
    }

    func closeInput() {
        Darwin.close(input)
    }
}

private func helloSocket(_ data: URL, hello: String) throws -> Int32 {
    let fd = try PeerSocket.stream()
    guard PeerSocket.connect(fd, to: PeerSocket.path(in: data).path) else {
        Darwin.close(fd)
        throw PeerFailure.unavailable
    }
    _ = PeerSocket.send(fd, Data((hello + "\n").utf8))
    return fd
}

private func folder() throws -> URL {
    let url = URL(fileURLWithPath: "/tmp").resolvingSymlinksInPath()
        .appendingPathComponent("peer-" + UUID().uuidString.prefix(8))
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

private func own() throws -> PeerPolicy {
    PeerPolicy(requirement: try PeerPolicy.ownRequirement(), hardened: false, identity: nil)
}

private let stranger = PeerPolicy(
    requirement: "identifier \"invalid.recall.peer\"",
    hardened: false,
    identity: nil
)

private func token(pid: Int32, version: Int32) -> audit_token_t {
    var token = audit_token_t()
    token.val.5 = UInt32(bitPattern: pid)
    token.val.7 = UInt32(bitPattern: version)
    return token
}

private func fakeSignature(
    team: String? = "TEAM123456",
    runtime: Bool = true,
    entitlements: [String: Bool] = [:]
) -> PeerSignature? {
    var fields: [String: Any] = [
        kSecCodeInfoIdentifier as String: "com.example.agent",
        kSecCodeInfoFlags as String: NSNumber(
            value: runtime ? SecCodeSignatureFlags.runtime.rawValue : 0
        ),
        kSecCodeInfoEntitlementsDict as String: entitlements,
    ]
    if let team { fields[kSecCodeInfoTeamIdentifier as String] = team }
    return PeerSignature(fields: fields)
}

enum LineageFault: String, CaseIterable, Sendable {
    case teamless, noRuntime, debuggable, dyldEnvironment, libraryValidation, unsigned
    case launchd, startedLater, restarted, reparented, otherToken
}

private struct Lineage {
    static let relay = PeerProcess(token(pid: 42, version: 3))

    var child = PeerStart(parent: 500, started: 2_000)
    var parent = PeerStart(parent: 1, started: 1_000)
    var parentLater: PeerStart?
    var childLater: PeerStart?
    var tokenPid: Int32 = 500
    var signature = fakeSignature()

    init(_ fault: LineageFault? = nil) {
        switch fault {
        case .teamless: signature = fakeSignature(team: nil)
        case .noRuntime: signature = fakeSignature(runtime: false)
        case .debuggable:
            signature = fakeSignature(entitlements: [
                "com.apple.security.get-task-allow": true
            ])
        case .dyldEnvironment:
            signature = fakeSignature(entitlements: [
                "com.apple.security.cs.allow-dyld-environment-variables": true
            ])
        case .libraryValidation:
            signature = fakeSignature(entitlements: [
                "com.apple.security.cs.disable-library-validation": true
            ])
        case .unsigned: signature = nil
        case .launchd: child = PeerStart(parent: 1, started: 2_000)
        case .startedLater: parent = PeerStart(parent: 1, started: 3_000)
        case .restarted: parentLater = PeerStart(parent: 1, started: 1_500)
        case .reparented: childLater = PeerStart(parent: 1, started: 2_000)
        case .otherToken: tokenPid = 501
        case nil: break
        }
    }

    func reading() -> PeerLineage {
        let calls = OSAllocatedUnfairLock(initialState: [Int32: Int]())
        let (child, parent, tokenPid, signature) = (child, parent, tokenPid, signature)
        let (parentLater, childLater) = (parentLater ?? parent, childLater ?? child)
        return PeerLineage(
            start: { pid in
                let first = calls.withLock { calls -> Bool in
                    calls[pid, default: 0] += 1
                    return calls[pid] == 1
                }
                if pid == Self.relay.pid { return first ? child : childLater }
                if pid == child.parent { return first ? parent : parentLater }
                return nil
            },
            token: { pid in pid == child.parent ? token(pid: tokenPid, version: 7) : nil },
            signature: { _ in signature }
        )
    }
}

@Suite(.timeLimit(.minutes(1)))
struct PeerTransportTests {
    @Test func aRelayReachesTheAppAndCarriesRequestsBothWays() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let registration = UUID()
        let relay = Relay(data: app.data, registration: registration, policy: try own())
        relay.send(#"{"id":1,"jsonrpc":"2.0","method":"initialize"}"#)
        #expect(relay.reply()?["result"] as? String == "initialize")
        let admission = try #require(app.admissions.withLock { $0.first })
        #expect(admission.userID == geteuid())
        #expect(admission.relayProcess.pid == getpid())
        #expect(admission.registration == registration)
        #expect(admission.nonce.count == 32)
        #expect(app.listener.recheck(session: admission.session))
        relay.closeInput()
        #expect(relay.end() == .clientClosed)
        #expect(app.waitForEnd(admission) == 1)
        #expect(app.waitForSessions([]))
        #expect(!app.listener.recheck(session: admission.session))
    }

    @Test func eachConnectionGetsItsOwnSessionAndNonce() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let first = Relay(data: app.data, policy: try own())
        let second = Relay(data: app.data, policy: try own())
        first.send(#"{"id":1,"method":"ping"}"#)
        second.send(#"{"id":1,"method":"ping"}"#)
        #expect(first.reply() != nil)
        #expect(second.reply() != nil)
        let admissions = app.admissions.withLock { $0 }
        #expect(admissions.count == 2)
        #expect(Set(admissions.map(\.session)).count == 2)
        #expect(Set(admissions.map(\.nonce)).count == 2)
        #expect(admissions.allSatisfy { $0.registration == nil })
        first.closeInput()
        second.closeInput()
        _ = (first.end(), second.end())
    }

    @Test func aRelayThatFailsTheAppsRequirementIsNeverAdmitted() throws {
        let app = try App(data: try folder(), policy: stranger)
        defer { app.listener.stop() }
        let relay = Relay(data: app.data, policy: try own())
        #expect(relay.end() == .refused(.refused))
        #expect(app.admissions.withLock { $0.isEmpty })
    }

    @Test(.enabled(if: PeerSignature.own()?.signature.hardened == false))
    func theProductionPolicyRefusesAPeerWithoutTeamAndHardenedRuntime() throws {
        #expect(throws: PeerFailure.unsigned) { _ = try PeerPolicy.recall() }
        let hardened = PeerPolicy(
            requirement: try PeerPolicy.ownRequirement(),
            hardened: true,
            identity: nil
        )
        let app = try App(data: try folder(), policy: hardened)
        defer { app.listener.stop() }
        #expect(Relay(data: app.data, policy: try own()).end() == .refused(.refused))
        #expect(app.admissions.withLock { $0.isEmpty })
        let reverse = try App(data: try folder(), policy: try own())
        defer { reverse.listener.stop() }
        #expect(Relay(data: reverse.data, policy: hardened).end() == .refused(.refused))
        #expect(reverse.admissions.withLock { $0.isEmpty })
    }

    @Test func aRelayRefusesAnAppThatFailsItsRequirementBeforeSendingAnything() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let relay = Relay(data: app.data, registration: UUID(), policy: stranger)
        #expect(relay.end() == .refused(.refused))
        #expect(app.admissions.withLock { $0.isEmpty })
    }

    @Test(arguments: [
        #"{"recall-relay":1,"registration":"not-a-uuid"}"#,
        #"{"client":"t3","recall-relay":1,"registration":""}"#,
        #"{"recall-relay":2,"registration":""}"#,
        #"{"id":1,"method":"initialize"}"#,
    ])
    func aForgedOrMissingHelloGetsNoAdmission(hello: String) throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let fd = try helloSocket(app.data, hello: hello)
        defer { Darwin.close(fd) }
        #expect(PeerLines(fd: fd).next() == nil)
        #expect(app.admissions.withLock { $0.isEmpty })
    }

    @Test func closingOneSessionEndsOnlyThatRelay() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let first = Relay(data: app.data, policy: try own())
        let second = Relay(data: app.data, policy: try own())
        first.send(#"{"id":1,"method":"ping"}"#)
        second.send(#"{"id":1,"method":"ping"}"#)
        _ = (first.reply(), second.reply())
        let admissions = app.admissions.withLock { $0 }
        let closed = try #require(admissions.first)
        let kept = try #require(admissions.last)
        #expect(app.listener.recheck(session: closed.session))
        app.listener.close(session: closed.session)
        #expect(app.session(closed)?.ends.withLock { $0 } == [false])
        #expect(!app.listener.recheck(session: closed.session))
        #expect(app.listener.recheck(session: kept.session))
        #expect(!app.listener.recheck(session: UUID()))
        let ended = [first, second].compactMap { relay -> Relay? in
            relay.send(#"{"id":2,"method":"ping"}"#)
            return relay.reply() == nil ? relay : nil
        }
        #expect(ended.count == 1)
        #expect(ended.first?.end() == .recallClosed)
        #expect(app.waitForSessions([kept.session]))
        #expect(app.session(kept)?.endCount == 0)
        first.closeInput()
        second.closeInput()
    }

    @Test func endedRunsOnceAfterTheSessionLeavesTheList() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let relay = Relay(data: app.data, policy: try own())
        relay.send(#"{"id":1,"method":"ping"}"#)
        _ = relay.reply()
        let admission = try #require(app.admissions.withLock { $0.first })
        relay.closeInput()
        #expect(relay.end() == .clientClosed)
        #expect(app.waitForEnd(admission) == 1)
        usleep(100_000)
        #expect(app.session(admission)?.ends.withLock { $0 } == [false])
    }

    @Test(arguments: [false, true])
    func aSessionRevokedWhileItIsAdmittedNeverOpens(all: Bool) throws {
        let app = try App(data: try folder(), policy: try own(), hold: true)
        defer { app.listener.stop() }
        let relay = Relay(data: app.data, policy: try own())
        #expect(app.arrived.wait(timeout: .now() + 5) == .success)
        defer { app.release.signal() }
        let admission = try #require(app.admissions.withLock { $0.first })
        if all {
            app.listener.closeAll()
        } else {
            app.listener.close(session: admission.session)
        }
        app.release.signal()
        #expect(relay.end() == .refused(.refused))
        #expect(app.waitForEnd(admission) == 1)
        #expect(app.listener.sessions.isEmpty)
        #expect(!app.listener.recheck(session: admission.session))
    }

    @Test func aCancelledRequestCancelsItsTaskAndTheSessionDecidesTheReply() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let relay = Relay(data: app.data, policy: try own())
        relay.send(#"{"id":6,"method":"quiet"}"#)
        relay.send(#"{"id":7,"method":"wait"}"#)
        relay.send(#"{"method":"notifications/cancelled","params":{"requestId":6}}"#)
        relay.send(#"{"method":"notifications/cancelled","params":{"requestId":7}}"#)
        relay.send(#"{"id":8,"method":"ping"}"#)
        let replies = [relay.reply(), relay.reply()].compactMap { $0 }
        let results = Dictionary(
            replies.compactMap { reply in
                (reply["id"] as? Int).map { ($0, reply["result"] as? String ?? "") }
            },
            uniquingKeysWith: { first, _ in first }
        )
        #expect(results == [7: "cancelled", 8: "ping"])
        let admission = try #require(app.admissions.withLock { $0.first })
        let session = try #require(app.session(admission))
        for _ in 0..<200 where session.cancelled.withLock({ $0.count < 2 }) { usleep(10_000) }
        #expect(Set(session.cancelled.withLock { $0 }) == [6, 7])
        usleep(100_000)
        relay.send(#"{"id":9,"method":"ping"}"#)
        #expect(relay.reply()?["id"] as? Int == 9)
        relay.closeInput()
        #expect(relay.end() == .clientClosed)
    }

    @Test func everyWrittenReplyIsReleasedWholeOnce() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let relay = Relay(data: app.data, policy: try own())
        relay.send(#"{"id":1,"method":"ping"}"#)
        relay.send(#"{"id":2,"method":"ping"}"#)
        #expect(relay.reply() != nil)
        #expect(relay.reply() != nil)
        let admission = try #require(app.admissions.withLock { $0.first })
        #expect(app.waitForRelease(admission, id: 1) == [.whole])
        #expect(app.waitForRelease(admission, id: 2) == [.whole])
        relay.closeInput()
        #expect(relay.end() == .clientClosed)
        #expect(app.session(admission)?.releases.withLock { $0 } == [1: [.whole], 2: [.whole]])
    }

    @Test func aReplyAfterTheConnectionEndsReachesNobodyAndIsReportedNone() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let relay = Relay(data: app.data, policy: try own())
        relay.send(#"{"id":1,"method":"ping"}"#)
        #expect(relay.reply() != nil)
        relay.send(#"{"id":5,"method":"wait"}"#)
        usleep(100_000)
        relay.closeInput()
        #expect(relay.end() == .clientClosed)
        #expect(relay.reply() == nil)
        let admission = try #require(app.admissions.withLock { $0.first })
        #expect(app.waitForRelease(admission, id: 5) == [.none])
        #expect(app.session(admission)?.cancelled.withLock { $0 } == [5])
    }

    @Test func anInterruptedWriteIsReportedPartialAndEndsTheConnection() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let fd = try helloSocket(app.data, hello: #"{"recall-relay":1,"registration":""}"#)
        let lines = PeerLines(fd: fd)
        #expect(lines.next().map { PeerSocket.isWelcome($0) } == true)
        let admission = try #require(app.admissions.withLock { $0.first })
        _ = PeerSocket.send(fd, Data(#"{"id":3,"method":"big"}"#.utf8 + [0x0A]))
        var watched = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        #expect(poll(&watched, 1, 10_000) == 1)
        usleep(50_000)
        Darwin.close(fd)
        #expect(app.waitForRelease(admission, id: 3) == [.partial])
        #expect(app.waitForEnd(admission) == 1)
    }

    @Test func aReleaseThatMissesItsDeadlineStopsThereWithAPartialCount() {
        var pair: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { pair.forEach { Darwin.close($0) } }
        let reply = Data(repeating: 0x78, count: 4 << 20)
        let started = ContinuousClock.now
        let release = PeerSocket.release(pair[0], reply, within: .milliseconds(200))
        let elapsed = ContinuousClock.now - started
        #expect(release == .partial)
        #expect(elapsed >= .milliseconds(200))
        #expect(elapsed < .seconds(2))
    }

    @Test func aSendThatFailsWithoutProofOfNothingCountsAsPossiblyReleased() {
        var pair: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { Darwin.close(pair[0]) }
        var on: Int32 = 1
        _ = setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        Darwin.close(pair[1])
        #expect(PeerSocket.release(pair[0], Data(repeating: 0x78, count: 16)) == .partial)
    }

    @Test func aReleaseWithNoTimeLeftSendsNothingAndSaysSo() {
        var pair: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { pair.forEach { Darwin.close($0) } }
        #expect(
            PeerSocket.release(pair[0], Data(repeating: 0x78, count: 16), within: .zero) == .none
        )
        var watched = pollfd(fd: pair[1], events: Int16(POLLIN), revents: 0)
        #expect(poll(&watched, 1, 100) == 0)
    }

    @Test func revokingAStalledWriteReportsPartialOnce() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let fd = try helloSocket(app.data, hello: #"{"recall-relay":1,"registration":""}"#)
        defer { Darwin.close(fd) }
        let lines = PeerLines(fd: fd)
        #expect(lines.next().map { PeerSocket.isWelcome($0) } == true)
        let admission = try #require(app.admissions.withLock { $0.first })
        _ = PeerSocket.send(fd, Data(#"{"id":4,"method":"big"}"#.utf8 + [0x0A]))
        var watched = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        #expect(poll(&watched, 1, 10_000) == 1)
        usleep(50_000)
        app.listener.close(session: admission.session)
        #expect(app.waitForRelease(admission, id: 4) == [.partial])
        #expect(app.session(admission)?.endCount == 1)
    }

    @Test func tooManyRequestsInFlightCloseTheConnection() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let relay = Relay(data: app.data, policy: try own())
        for id in 1...PeerConnection.flightLimit + 1 {
            relay.send(#"{"id":\#(id),"method":"wait"}"#)
        }
        #expect(relay.end() == .recallClosed)
        let admission = try #require(app.admissions.withLock { $0.first })
        #expect(app.waitForEnd(admission) == 1)
        relay.closeInput()
    }

    @Test func aDuplicateRequestIdInFlightClosesTheConnection() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let relay = Relay(data: app.data, policy: try own())
        relay.send(#"{"id":1,"method":"wait"}"#)
        relay.send(#"{"id":1,"method":"wait"}"#)
        #expect(relay.end() == .recallClosed)
        relay.closeInput()
    }

    @Test func aFifthSessionIsRefused() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let policy = try own()
        let open = (0..<PeerListener.sessionLimit).map { _ in
            Relay(data: app.data, policy: policy)
        }
        for relay in open {
            relay.send(#"{"id":1,"method":"ping"}"#)
            #expect(relay.reply() != nil)
        }
        #expect(Relay(data: app.data, policy: try own()).end() == .refused(.refused))
        #expect(app.admissions.withLock { $0.count } == PeerListener.sessionLimit)
        open.forEach { $0.closeInput() }
        open.forEach { _ = $0.end() }
    }

    @Test func anOversizeLineClosesTheConnection() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let fd = try helloSocket(app.data, hello: #"{"recall-relay":1,"registration":""}"#)
        defer { Darwin.close(fd) }
        let lines = PeerLines(fd: fd)
        #expect(lines.next().map { PeerSocket.isWelcome($0) } == true)
        let admission = try #require(app.admissions.withLock { $0.first })
        _ = PeerSocket.send(fd, Data(repeating: 0x20, count: PeerSocket.lineLimit + 2))
        #expect(app.waitForEnd(admission) == 1)
        #expect(lines.next() == nil)
    }

    @Test func stopEndsLiveSessionsAndRemovesTheSocket() throws {
        let app = try App(data: try folder(), policy: try own())
        let relay = Relay(data: app.data, policy: try own())
        relay.send(#"{"id":1,"method":"ping"}"#)
        _ = relay.reply()
        let admission = try #require(app.admissions.withLock { $0.first })
        app.listener.stop()
        #expect(app.session(admission)?.endCount == 1)
        #expect(relay.end() == .recallClosed)
        #expect(PeerSocket.entry(at: PeerSocket.path(in: app.data).path) == nil)
        #expect(Relay(data: app.data, policy: try own()).end() == .refused(.unavailable))
        relay.closeInput()
    }

    @Test func aSecondListenerIsBusyAndAStaleSocketIsReplaced() throws {
        let data = try folder()
        let first = try App(data: data, policy: try own())
        #expect(throws: PeerFailure.busy) { _ = try App(data: data, policy: try own()) }
        first.listener.stop()
        let path = PeerSocket.path(in: data).path
        #expect(PeerSocket.entry(at: path) == nil)
        let stale = try PeerSocket.stream()
        try PeerSocket.bind(stale, to: path)
        Darwin.close(stale)
        let second = try App(data: data, policy: try own())
        defer { second.listener.stop() }
        let relay = Relay(data: data, policy: try own())
        relay.send(#"{"id":1,"method":"ping"}"#)
        #expect(relay.reply() != nil)
        relay.closeInput()
        _ = relay.end()
    }

    @Test func stopLeavesASocketItDidNotCreate() throws {
        let data = try folder()
        let app = try App(data: data, policy: try own())
        let path = PeerSocket.path(in: data).path
        #expect(unlink(path) == 0)
        let other = try PeerSocket.stream()
        try PeerSocket.bind(other, to: path)
        defer { Darwin.close(other) }
        app.listener.stop()
        #expect(PeerSocket.entry(at: path) != nil)
    }

    @Test func aFolderOthersCanEnterOrALinkIsRefused() throws {
        let data = try folder()
        let relayFolder = PeerSocket.folder(in: data)
        try FileManager.default.createDirectory(at: relayFolder, withIntermediateDirectories: false)
        #expect(chmod(relayFolder.path, 0o755) == 0)
        #expect(throws: PeerFailure.unsafeFolder) { _ = try App(data: data, policy: try own()) }
        #expect(Relay(data: data, policy: try own()).end() == .refused(.unsafeFolder))
        let linked = try folder()
        let target = try folder()
        #expect(chmod(target.path, 0o700) == 0)
        try FileManager.default.createSymbolicLink(
            at: PeerSocket.folder(in: linked),
            withDestinationURL: target
        )
        #expect(throws: PeerFailure.unsafeFolder) { _ = try App(data: linked, policy: try own()) }
    }

    @Test func aRelayWithNoListenerReportsUnavailable() throws {
        #expect(Relay(data: try folder(), policy: try own()).end() == .refused(.unavailable))
    }

    @Test func aLiveHardenedTeamSignedParentIsLabelled() {
        let label = PeerLauncher.parent(of: Lineage.relay, reading: Lineage().reading())
        #expect(
            label
                == .signed(
                    PeerIdentity(team: "TEAM123456", identifier: "com.example.agent"),
                    PeerProcess(token(pid: 500, version: 7))
                )
        )
    }

    @Test(arguments: LineageFault.allCases)
    func anyDoubtAboutTheParentLeavesItUnidentified(fault: LineageFault) {
        let label = PeerLauncher.parent(of: Lineage.relay, reading: Lineage(fault).reading())
        #expect(label == .unidentified)
    }

    @Test func theKernelLineageOfARealChildIsReadAndForgottenOnExit() throws {
        var child: pid_t = 0
        let arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("5"), nil]
        defer { arguments.forEach { free($0) } }
        #expect(posix_spawn(&child, "/bin/sleep", nil, nil, arguments, nil) == 0)
        let live = try #require(PeerLauncher.auditToken(pid: child))
        let process = PeerProcess(live)
        #expect(process.pid == child)
        #expect(PeerStart(pid: child)?.parent == getpid())
        let parent = try #require(PeerLauncher.auditToken(pid: getpid()))
        #expect(PeerProcess(parent).pid == getpid())
        let expected = Self.ownIdentity().map { PeerLauncher.signed($0, PeerProcess(parent)) }
        #expect(PeerLauncher.parent(of: process) == expected ?? .unidentified)
        kill(child, SIGKILL)
        var status: Int32 = 0
        waitpid(child, &status, 0)
        #expect(PeerStart(pid: child) == nil)
        #expect(PeerLauncher.parent(of: process) == .unidentified)
    }

    private static func ownIdentity() -> PeerIdentity? {
        guard let own = PeerSignature.own()?.signature, own.hardened, let team = own.team else {
            return nil
        }
        return PeerIdentity(team: team, identifier: own.identifier)
    }
}
