import Darwin
import Foundation
import Testing
import os

@testable import RecallKit

private final class EchoSession: PeerSession {
    let ends = OSAllocatedUnfairLock(initialState: 0)
    let cancelled = OSAllocatedUnfairLock(initialState: [Int]())

    func handle(_ message: Data) async -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: message) as? [String: Any],
            let id = object["id"] as? Int
        else { return nil }
        if object["method"] as? String == "wait" {
            try? await Task.sleep(for: .seconds(30))
            if Task.isCancelled { cancelled.withLock { $0.append(id) } }
        }
        return try? JSONSerialization.data(
            withJSONObject: ["id": id, "result": object["method"] ?? ""],
            options: .sortedKeys
        )
    }

    func ended() {
        ends.withLock { $0 += 1 }
    }
}

private final class App: Sendable {
    let data: URL
    let listener: PeerListener
    let admissions = OSAllocatedUnfairLock(initialState: [PeerAdmission]())
    let sessions = OSAllocatedUnfairLock(initialState: [UUID: EchoSession]())

    init(data: URL, policy: PeerPolicy) throws {
        self.data = data
        let admissions = admissions
        let sessions = sessions
        listener = try PeerListener(dataDirectory: data, policy: policy) { admission in
            let session = EchoSession()
            admissions.withLock { $0.append(admission) }
            sessions.withLock { $0[admission.session] = session }
            return session
        }
    }

    func session(_ admission: PeerAdmission) -> EchoSession? {
        sessions.withLock { $0[admission.session] }
    }

    func waitForEnd(_ admission: PeerAdmission) -> Int {
        for _ in 0..<200 {
            if let ends = session(admission)?.ends.withLock({ $0 }), ends > 0 { return ends }
            usleep(10_000)
        }
        return 0
    }
}

private final class Relay {
    let input: Int32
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
        relay.closeInput()
        #expect(relay.end() == .clientClosed)
        #expect(app.waitForEnd(admission) == 1)
        #expect(app.listener.sessions.isEmpty)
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
        #expect(app.session(closed)?.ends.withLock { $0 } == 1)
        #expect(!app.listener.recheck(session: closed.session))
        #expect(app.listener.recheck(session: kept.session))
        #expect(!app.listener.recheck(session: UUID()))
        let ended = [first, second].compactMap { relay -> Relay? in
            relay.send(#"{"id":2,"method":"ping"}"#)
            return relay.reply() == nil ? relay : nil
        }
        #expect(ended.count == 1)
        #expect(ended.first?.end() == .recallClosed)
        #expect(app.listener.sessions == [kept.session])
        #expect(app.session(kept)?.ends.withLock { $0 } == 0)
        first.closeInput()
        second.closeInput()
    }

    @Test func aCancelledRequestEndsItsTaskAndSendsNoReply() throws {
        let app = try App(data: try folder(), policy: try own())
        defer { app.listener.stop() }
        let relay = Relay(data: app.data, policy: try own())
        relay.send(#"{"id":7,"method":"wait"}"#)
        relay.send(#"{"method":"notifications/cancelled","params":{"requestId":7}}"#)
        relay.send(#"{"id":8,"method":"ping"}"#)
        #expect(relay.reply()?["id"] as? Int == 8)
        let admission = try #require(app.admissions.withLock { $0.first })
        let session = try #require(app.session(admission))
        for _ in 0..<200 where session.cancelled.withLock({ $0.isEmpty }) { usleep(10_000) }
        #expect(session.cancelled.withLock { $0 } == [7])
        relay.closeInput()
        #expect(relay.end() == .clientClosed)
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

    @Test func theLauncherLabelNamesOnlyALiveSignedParent() throws {
        let own = PeerSignature.own()
        let expected: PeerLauncher? = own?.signature.team == nil ? .unidentified : nil
        var child: pid_t = 0
        let arguments = ["/bin/sleep", "5"].map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }
        #expect(posix_spawn(&child, "/bin/sleep", nil, nil, arguments, nil) == 0)
        let process = try #require(PeerProcessProbe.process(pid: child))
        let label = PeerLauncher.parent(of: process)
        if let expected {
            #expect(label == expected)
        } else if case .signed(_, let parent) = label {
            #expect(parent.pid == getpid())
        } else {
            Issue.record("a signed parent was not labelled")
        }
        kill(child, SIGKILL)
        var status: Int32 = 0
        waitpid(child, &status, 0)
        #expect(PeerLauncher.parent(of: process) == .unidentified)
    }
}

private enum PeerProcessProbe {
    static func process(pid: pid_t) -> PeerProcess? {
        var port = mach_port_name_t()
        guard task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, port) }
        var token = audit_token_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size
        )
        let status = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(port, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? PeerProcess(token) : nil
    }
}
