import Darwin
import Foundation
import Testing
import os

@testable import RecallKit

private let start = Date(timeIntervalSinceReferenceDate: 800_000_000.25)

private func host(boot: String = "boot-a", started: Date = start) -> SessionHost {
    SessionHost(boot: boot, pid: getpid(), started: { _ in started })
}

private func dataFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("sessions-" + UUID().uuidString.prefix(8), isDirectory: true)
    try FileManager.default.createDirectory(
        at: url,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    return url
}

private func mode(_ url: URL) -> mode_t {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return 0 }
    return info.st_mode & 0o777
}

private func names(_ data: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: RecallSessions.folder(in: data).path)
}

private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<500 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

private func stop(boot: String = "boot-a", at date: Date = Date()) -> SessionStop {
    SessionStop(
        id: UUID(),
        reason: .quit,
        requestedAt: date,
        boot: boot,
        holdUntil: date.addingTimeInterval(30)
    )
}

@Suite(.timeLimit(.minutes(5)))
struct RecallSessionsTests {
    @Test func aLeaseIsLiveWhileHeldAndLeavesNothingWhenItEnds() throws {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }

        let lease = try RecallSessions.register(.mcp, in: data, host: host())

        #expect(RecallSessions.live(in: data, host: host()) == [lease.record])
        #expect(mode(RecallSessions.folder(in: data)) == 0o700)
        let file = RecallSessions.folder(in: data)
            .appendingPathComponent(lease.record.id.uuidString + ".session")
        #expect(mode(file) == 0o600)
        lease.end()
        #expect(RecallSessions.live(in: data, host: host()).isEmpty)
        #expect(try names(data).isEmpty)
    }

    @Test func theRealProcessAndBootAreRecognised() throws {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }

        let lease = try RecallSessions.register(.visualRelay, in: data)
        defer { lease.end() }

        #expect(!SessionHost.current.boot.isEmpty)
        #expect(lease.record.pid == getpid())
        #expect(RecallSessions.live(in: data) == [lease.record])
    }

    @Test func aLeaseLeftByAnEndedProcessIsRemovedAndNotCounted() throws {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }
        let folder = try RecallSessions.privateFolder(in: data)
        let record = SessionRecord(
            id: UUID(),
            kind: .mcp,
            pid: getpid(),
            started: start,
            boot: "boot-a"
        )
        let file = folder.appendingPathComponent(record.id.uuidString + ".session")
        try JSONEncoder().encode(record).write(to: file)

        #expect(RecallSessions.live(in: data, host: host()).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aLeaseFromAnotherBootOrAReusedProcessIDIsNotCounted() throws {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }
        let lease = try RecallSessions.register(.mcp, in: data, host: host())
        defer { lease.end() }

        #expect(RecallSessions.live(in: data, host: host(boot: "boot-b")).isEmpty)
        let reused = host(started: start.addingTimeInterval(5))
        #expect(RecallSessions.live(in: data, host: reused).isEmpty)
        #expect(RecallSessions.live(in: data, host: host()) == [lease.record])
    }

    @Test func aStopHoldsOnlyOnThisBootUntilItsTimeRunsOut() throws {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }

        let requested = try RecallSessions.requestStop(
            .quit,
            hold: 30,
            in: data,
            host: host(),
            now: start
        )

        #expect(RecallSessions.activeStop(in: data, host: host(), now: start + 29) == requested)
        #expect(RecallSessions.activeStop(in: data, host: host(), now: start + 30) == nil)
        #expect(RecallSessions.activeStop(in: data, host: host(), now: start - 10) == nil)
        let otherBoot = host(boot: "boot-b")
        #expect(RecallSessions.activeStop(in: data, host: otherBoot, now: start + 1) == nil)
    }

    @Test func aQuitNeitherShortensNorReplacesAnUpdateStop() throws {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }
        let update = try RecallSessions.requestStop(
            .update,
            hold: 120,
            in: data,
            host: host(),
            now: start
        )

        let quit = try RecallSessions.requestStop(
            .quit,
            hold: 30,
            in: data,
            host: host(),
            now: start + 1
        )
        let later = try RecallSessions.requestStop(
            .quit,
            hold: 30,
            in: data,
            host: host(),
            now: start + 110
        )

        #expect(quit == update)
        #expect(later.id == update.id)
        #expect(later.reason == .update)
        #expect(later.holdUntil == start + 140)
        RecallSessions.clearStop(in: data) { $0.reason == .quit }
        #expect(RecallSessions.activeStop(in: data, host: host(), now: start + 111) == later)
        RecallSessions.clearStop(in: data) { $0.id == update.id }
        #expect(RecallSessions.activeStop(in: data, host: host(), now: start + 111) == nil)
    }

    @Test func anOpenFolderIsNeitherUsedNorTrusted() throws {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }
        let folder = RecallSessions.folder(in: data)
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o755]
        )
        try JSONEncoder().encode(stop()).write(to: folder.appendingPathComponent("stop.json"))

        #expect(throws: SessionFailure.unsafeFolder) {
            try RecallSessions.register(.mcp, in: data, host: host())
        }
        #expect(throws: SessionFailure.unsafeFolder) {
            try RecallSessions.requestStop(.quit, hold: 30, in: data, host: host())
        }
        #expect(RecallSessions.activeStop(in: data, host: host()) == nil)
    }

    @Test func aLinkedStopFileIsIgnored() throws {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }
        let folder = try RecallSessions.privateFolder(in: data)
        let elsewhere = data.appendingPathComponent("elsewhere.json")
        try JSONEncoder().encode(stop()).write(to: elsewhere)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("stop.json"),
            withDestinationURL: elsewhere
        )

        #expect(RecallSessions.activeStop(in: data, host: host()) == nil)
    }

    @Test func aLeaseHearsANewStopPromptlyAndOnlyOnce() async throws {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }
        let lease = try RecallSessions.register(.mcp, in: data, host: host())
        defer { lease.end() }
        let heard = OSAllocatedUnfairLock(initialState: [SessionStop]())
        lease.onStop(every: 30) { stop in heard.withLock { $0.append(stop) } }
        try await Task.sleep(for: .milliseconds(50))
        #expect(heard.withLock { $0 }.isEmpty)

        let first = try RecallSessions.requestStop(.quit, hold: 30, in: data, host: host())
        #expect(await eventually { heard.withLock { $0 } == [first] })
        RecallSessions.clearStop(in: data) { _ in true }
        try RecallSessions.requestStop(.update, hold: 60, in: data, host: host())
        try await Task.sleep(for: .milliseconds(200))

        #expect(heard.withLock { $0 } == [first])
    }

    @Test func aSessionStartedDuringAStopHearsItAtOnce() async throws {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }
        let active = try RecallSessions.requestStop(.update, hold: 60, in: data, host: host())
        let lease = try RecallSessions.register(.mcp, in: data, host: host())
        defer { lease.end() }
        let heard = OSAllocatedUnfairLock<SessionStop?>(initialState: nil)

        lease.onStop(every: 30) { stop in heard.withLock { $0 = stop } }

        #expect(await eventually { heard.withLock { $0 } == active })
    }

    @Test func anEndedLeaseHearsNothing() async throws {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }
        let lease = try RecallSessions.register(.mcp, in: data, host: host())
        let heard = OSAllocatedUnfairLock(initialState: 0)
        lease.onStop(every: 0.05) { _ in heard.withLock { $0 += 1 } }

        lease.end()
        try RecallSessions.requestStop(.quit, hold: 30, in: data, host: host())
        try await Task.sleep(for: .milliseconds(200))

        #expect(heard.withLock { $0 } == 0)
        #expect(try names(data) == ["stop.json"])
    }

    @Test func drainingReportsOpenLeasesUntilTheyEnd() throws {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }
        let lease = try RecallSessions.register(.mcp, in: data, host: host())

        let waiting = RecallSessions.waitForDrain(in: data, timeout: 0, host: host()) { _ in }
        var pauses = 0
        let drained = RecallSessions.waitForDrain(in: data, timeout: 60, host: host()) { _ in
            pauses += 1
            if pauses == 2 { lease.end() }
        }

        #expect(waiting == .remaining([lease.record]))
        #expect(drained == .drained)
        #expect(pauses == 2)
    }

    @Test func aMissingDataFolderIsNotCreated() throws {
        let data = FileManager.default.temporaryDirectory
            .appendingPathComponent("sessions-" + UUID().uuidString.prefix(8), isDirectory: true)

        #expect(throws: SessionFailure.unavailable) {
            try RecallSessions.requestStop(.quit, hold: 30, in: data, host: host())
        }
        #expect(throws: SessionFailure.unavailable) {
            try RecallSessions.register(.mcp, in: data, host: host())
        }
        #expect(!FileManager.default.fileExists(atPath: data.path))
    }
}
