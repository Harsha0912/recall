import Darwin
import Foundation
import RecallCore
import Testing

@testable import RecallKit

private let start = Date(timeIntervalSince1970: 1_800_000_000.25)

private func temporaryData() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("update-box-" + UUID().uuidString.prefix(8), isDirectory: true)
    try FileManager.default.createDirectory(
        at: url,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    return url
}

private func names(_ box: UpdateNowBox) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: box.folder.path)) ?? [])
        .filter { $0 != UpdateNowBox.lockName }.sorted()
}

private func mode(_ path: String) -> mode_t {
    var info = stat()
    _ = lstat(path, &info)
    return info.st_mode & 0o777
}

private func age(_ path: String, seconds: TimeInterval, from now: Date) {
    let when = now.addingTimeInterval(-seconds).timeIntervalSince1970
    var times = [
        timeval(tv_sec: Int(when), tv_usec: 0), timeval(tv_sec: Int(when), tv_usec: 0),
    ]
    _ = lutimes(path, &times)
}

@Test func aRequestIsTakenOnceAndOnlyByItsOwnLaunch() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let launch = UUID()
    let request = UpdateNowRequest(
        action: .start,
        requestedAt: start,
        launchID: launch,
        session: UUID()
    )

    try box.post(request)
    #expect(mode(box.folder.path) == 0o700)
    #expect(mode(box.folder.appendingPathComponent(request.id.uuidString + ".json").path) == 0o600)
    #expect(box.take(launch: UUID(), now: start) == UpdateNowBox.Taken())
    #expect(names(box).isEmpty)

    try box.post(request)
    #expect(box.take(launch: launch, now: start.addingTimeInterval(1)).fresh == [request])
    #expect(box.take(launch: launch, now: start.addingTimeInterval(2)) == UpdateNowBox.Taken())
    #expect(names(box).isEmpty)
}

@Test func requestsOutsideTheirLifetimeAreReturnedAsExpiredAndNeverActedOn() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let launch = UUID()
    let life = UpdateNowRequest.lifetime
    #expect(life <= 15)
    let now = start.addingTimeInterval(2 * life + 1)
    let old = UpdateNowRequest(action: .start, requestedAt: start, launchID: launch)
    let future = UpdateNowRequest(
        action: .cancel,
        requestedAt: now.addingTimeInterval(life + 1),
        launchID: launch
    )
    let edge = UpdateNowRequest(
        action: .check,
        requestedAt: now.addingTimeInterval(-life),
        launchID: launch
    )
    for request in [old, future, edge] { try box.post(request) }

    let taken = box.take(launch: launch, now: now)

    #expect(taken.fresh == [edge])
    #expect(taken.expired == [old, future].sorted { $0.requestedAt < $1.requestedAt })
    #expect(names(box).isEmpty)
}

@Test func sameMomentRequestsAreTakenInAStableOrder() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let launch = UUID()
    let requests = (0..<6).map { index in
        UpdateNowRequest(
            action: index.isMultiple(of: 2) ? .check : .cancel,
            requestedAt: start.addingTimeInterval(index < 3 ? 0 : 1),
            launchID: launch
        )
    }
    for request in requests.reversed() { try box.post(request) }

    let taken = box.take(launch: launch, now: start.addingTimeInterval(2)).fresh

    #expect(Set(taken.map(\.id)) == Set(requests.map(\.id)))
    #expect(taken.map(\.requestedAt) == taken.map(\.requestedAt).sorted())
    let first = taken.prefix(3).map(\.id.uuidString)
    #expect(first == first.sorted())
}

private enum Scheduling: CaseIterable {
    case threads
    case withdrawFirst
    case takeFirst
}

private func waitUntil(_ limit: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(limit)
    while !condition() {
        guard Date() < deadline else { return false }
        usleep(1_000)
    }
    return true
}

private struct RaceFailure: Error, CustomStringConvertible {
    let description: String
}

private struct Raced {
    let withdrawal: UpdateNowBox.Withdrawal
    let taken: UpdateNowBox.Taken
}

private func race(
    _ box: UpdateNowBox,
    _ request: UpdateNowRequest,
    claimedAt: Date,
    scheduling: Scheduling = .threads
) throws -> Raced {
    let withdrawal = Locked<UpdateNowBox.Withdrawal?>(nil)
    let taken = Locked<UpdateNowBox.Taken?>(nil)
    let withdraw: @Sendable () -> Void = {
        let result = box.withdraw(request.id)
        withdrawal.update { $0 = result }
    }
    let take: @Sendable () -> Void = {
        let result = box.take(launch: request.launchID, now: claimedAt)
        taken.update { $0 = result }
    }
    switch scheduling {
    case .withdrawFirst:
        withdraw()
        take()
    case .takeFirst:
        take()
        withdraw()
    case .threads:
        try overlap([withdraw, take])
    }
    guard let withdrawal = withdrawal.value, let taken = taken.value else {
        throw RaceFailure(description: "a side finished without a result")
    }
    return Raced(withdrawal: withdrawal, taken: taken)
}

private func overlap(_ sides: [@Sendable () -> Void]) throws {
    let arrived = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let finished = DispatchGroup()
    let go = Locked(false)
    let stranded = Locked(0)
    for side in sides {
        finished.enter()
        Thread {
            arrived.signal()
            if release.wait(timeout: .now() + 30) == .timedOut {
                stranded.update { $0 += 1 }
            } else if go.value {
                side()
            }
            finished.leave()
        }.start()
    }
    var arrivals = 0
    while arrivals < sides.count, arrived.wait(timeout: .now() + 30) == .success {
        arrivals += 1
    }
    go.update { $0 = arrivals == sides.count }
    for _ in sides { release.signal() }
    guard finished.wait(timeout: .now() + 30) == .success else {
        throw RaceFailure(description: "a side never finished")
    }
    guard arrivals == sides.count else {
        throw RaceFailure(description: "only \(arrivals) of \(sides.count) sides arrived")
    }
    guard stranded.value == 0 else {
        throw RaceFailure(description: "a side was never released")
    }
}

private final class Churn: Sendable {
    let folder: URL
    private let done = Locked(false)
    private let stopped = Locked(false)

    init() throws {
        folder = try temporaryData()
        let folder = folder
        let done = done
        let stopped = stopped
        Thread {
            var round = 0
            while !done.value {
                let file = folder.appendingPathComponent("\(round % 8).tmp")
                try? Data("x".utf8).write(to: file)
                rename(file.path, folder.appendingPathComponent("\(round % 8).json").path)
                unlink(folder.appendingPathComponent("\((round + 4) % 8).json").path)
                round += 1
                usleep(200)
            }
            stopped.update { $0 = true }
        }.start()
    }

    func stop() -> Bool {
        done.update { $0 = true }
        let ended = waitUntil(10) { stopped.value }
        try? FileManager.default.removeItem(at: folder)
        return ended
    }
}

private func ownership(
    _ withdrawal: UpdateNowBox.Withdrawal,
    _ taken: UpdateNowBox.Taken,
    of request: UpdateNowRequest
) -> String? {
    let claimed = taken.fresh.contains(request)
    switch withdrawal {
    case .withdrawn where claimed: return "withdrawn and claimed"
    case .taken where !claimed: return "neither withdrawn nor claimed"
    case .uncertain: return "uncertain"
    default: return taken.expired.isEmpty ? nil : "claimed as expired"
    }
}

@Test func withdrawingAndTakingALiveRequestHaveExactlyOneWinner() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let launch = UUID()

    for (scheduling, expected) in [
        (Scheduling.withdrawFirst, UpdateNowBox.Withdrawal.withdrawn), (.takeFirst, .taken),
    ] {
        let request = UpdateNowRequest(action: .start, requestedAt: start, launchID: launch)
        try box.post(request)
        let raced = try race(box, request, claimedAt: start, scheduling: scheduling)
        #expect(raced.withdrawal == expected)
        #expect(raced.taken.fresh == (expected == .taken ? [request] : []))
        #expect(ownership(raced.withdrawal, raced.taken, of: request) == nil)
    }

    let holder = try LockHolder(box)
    let held = UpdateNowRequest(action: .start, requestedAt: start, launchID: launch)
    try box.post(held)
    #expect(box.take(launch: launch, now: start) == UpdateNowBox.Taken())
    holder.release()
    #expect(box.withdraw(held.id) == .withdrawn)
    #expect(box.take(launch: launch, now: start) == UpdateNowBox.Taken())

    let churn = try Churn()
    defer { #expect(churn.stop()) }
    var problems: [String] = []
    for _ in 0..<400 {
        let request = UpdateNowRequest(action: .start, requestedAt: start, launchID: launch)
        try box.post(request)
        let raced = try race(box, request, claimedAt: start)
        if let problem = ownership(raced.withdrawal, raced.taken, of: request) {
            problems.append(problem)
        }
    }
    #expect(problems.isEmpty)
    #expect(names(box).isEmpty)
}

@Test func aRequestTheCommandCouldWithdrawIsNeverFreshForTheApp() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let launch = UUID()
    #expect(UpdateNowClient.answerLimit > UpdateNowRequest.lifetime)
    let withdrawnAt = start.addingTimeInterval(UpdateNowClient.answerLimit)
    for scheduling in Scheduling.allCases {
        for _ in 0..<(scheduling == .threads ? 200 : 2) {
            let request = UpdateNowRequest(action: .start, requestedAt: start, launchID: launch)
            try box.post(request)
            let raced = try race(box, request, claimedAt: withdrawnAt, scheduling: scheduling)
            #expect(raced.taken.fresh.isEmpty)
            #expect(raced.withdrawal != .uncertain)
            #expect((raced.withdrawal == .taken) == raced.taken.expired.contains(request))
            if scheduling == .withdrawFirst { #expect(raced.withdrawal == .withdrawn) }
            if scheduling == .takeFirst {
                #expect(raced.withdrawal == .taken)
                #expect(raced.taken.expired == [request])
            }
        }
    }
    #expect(names(box).isEmpty)
}

private final class LockHolder: @unchecked Sendable {
    let descriptor: Int32

    init(_ box: UpdateNowBox) throws {
        descriptor = open(
            box.folder.appendingPathComponent(UpdateNowBox.lockName).path,
            O_RDWR | O_CREAT,
            0o600
        )
        guard descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw POSIXError(.EBUSY)
        }
    }

    func release() {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}

@Test func aStalledTakeLeavesTheWithdrawalUncertainAndTheRequestUnanswered() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let launch = UUID()
    let request = UpdateNowRequest(action: .start, requestedAt: start, launchID: launch)
    try box.post(request)

    let stalled = try LockHolder(box)
    #expect(box.withdraw(request.id, waiting: 0.2) == .uncertain)
    #expect(box.take(launch: launch, now: start) == UpdateNowBox.Taken())
    box.clear()
    #expect(names(box).contains(request.id.uuidString + ".json"))

    let released = Locked(false)
    Thread {
        usleep(300_000)
        released.update { $0 = true }
        stalled.release()
    }.start()
    #expect(box.withdraw(request.id, waiting: 30) == .withdrawn)
    #expect(released.value)
    #expect(box.take(launch: launch, now: start) == UpdateNowBox.Taken())
}

@Test func aTakeJudgesFreshnessWhenItClaimsNotWhenItStarted() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let launch = UUID()
    let first = UpdateNowRequest(action: .start, requestedAt: start, launchID: launch)
    let second = UpdateNowRequest(
        action: .cancel,
        requestedAt: start.addingTimeInterval(0.5),
        launchID: launch
    )
    try box.post(first)
    try box.post(second)
    let reads = Locked(0)

    let taken = box.take(launch: launch) {
        reads.update { $0 += 1 }
        return start.addingTimeInterval(reads.value == 1 ? 1 : UpdateNowRequest.lifetime + 5)
    }

    #expect(taken.fresh.count == 1)
    #expect(taken.expired.count == 1)
    #expect(Set((taken.fresh + taken.expired).map(\.id)) == [first.id, second.id])
}

@Test func theLockIsAPrivateFileThatCleanupNeverRemoves() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let launch = UUID()
    let request = UpdateNowRequest(action: .check, requestedAt: start, launchID: launch)
    try box.post(request)
    #expect(box.take(launch: launch, now: start).fresh == [request])
    box.clear()
    let lock = box.folder.appendingPathComponent(UpdateNowBox.lockName)
    #expect(names(box).isEmpty)
    #expect(FileManager.default.fileExists(atPath: lock.path))
    #expect(mode(lock.path) == 0o600)

    try FileManager.default.removeItem(at: lock)
    let elsewhere = data.appendingPathComponent("elsewhere")
    try Data().write(to: elsewhere)
    try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: elsewhere)
    let linked = UpdateNowRequest(action: .start, requestedAt: start, launchID: launch)
    try box.post(linked)
    #expect(box.take(launch: launch, now: start) == UpdateNowBox.Taken())
    #expect(box.withdraw(linked.id, waiting: 0.1) == .uncertain)
    box.clear()
    #expect(names(box) == [linked.id.uuidString + ".json"])
    #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: lock.path)) != nil)
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func update(_ change: (inout Value) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&stored)
    }
}

private struct Strangers {
    let kept: [String]
    let removedWhenStale: [String]

    init(in box: UpdateNowBox, now: Date) throws {
        let folder = box.folder
        let old = 3 * UpdateNowRequest.lifetime
        let outside = folder.deletingLastPathComponent().appendingPathComponent("outside.json")
        try JSONEncoder().encode(
            UpdateNowRequest(action: .start, requestedAt: now, launchID: UUID())
        ).write(to: outside)
        func file(_ name: String, age seconds: TimeInterval) throws -> String {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
            age(folder.appendingPathComponent(name).path, seconds: seconds, from: now)
            return name
        }
        func link(_ name: String) throws -> String {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: outside)
            age(url.path, seconds: old, from: now)
            return name
        }
        let lower = UUID().uuidString.lowercased()
        let folderNamed = UUID().uuidString + ".json"
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent(folderNamed),
            withIntermediateDirectories: false
        )
        kept = [
            try file("notes.txt", age: old),
            try file(lower + ".json", age: old),
            try file(lower + ".tmp", age: old),
            try file(UUID().uuidString + ".json.bak", age: old),
            try file(UUID().uuidString + ".JSON", age: old),
            try file("{" + UUID().uuidString + "}.json", age: old),
            try file(UUID().uuidString + ".tmp", age: 1),
            try file(UUID().uuidString + ".taken", age: 1),
            try link(UUID().uuidString + ".json"),
            try link(UUID().uuidString + ".tmp"),
            try link(UUID().uuidString + ".taken"),
            try link("elsewhere"),
            folderNamed,
        ].sorted()
        removedWhenStale = [
            try file(UUID().uuidString + ".tmp", age: old),
            try file(UUID().uuidString + ".taken", age: old),
        ]
    }
}

@Test func damagedOversizedAndMismatchedRequestsAreNeverActedOn() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let launch = UUID()
    let valid = UpdateNowRequest(action: .start, requestedAt: start, launchID: launch)
    try box.post(valid)
    #expect(box.take(launch: UUID(), now: start).fresh.isEmpty)
    #expect(names(box).isEmpty)

    try Data("{not json".utf8).write(
        to: box.folder.appendingPathComponent(UUID().uuidString + ".json")
    )
    let oversized = UUID()
    var padded =
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(valid)) as? [String: Any]
    padded?["id"] = oversized.uuidString
    padded?["padding"] = String(repeating: "x", count: UpdateNowBox.sizeLimit)
    try JSONSerialization.data(withJSONObject: padded ?? [:])
        .write(to: box.folder.appendingPathComponent(oversized.uuidString + ".json"))
    try JSONEncoder().encode(valid).write(
        to: box.folder.appendingPathComponent(UUID().uuidString + ".json")
    )

    #expect(box.take(launch: launch, now: start) == UpdateNowBox.Taken())
    #expect(names(box).isEmpty)
}

@Test func takingOnlyRemovesThisBoxsOwnStaleRemnants() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let launch = UUID()
    let request = UpdateNowRequest(action: .check, requestedAt: start, launchID: launch)
    try box.post(request)
    let strangers = try Strangers(in: box, now: start)
    let outside = data.appendingPathComponent("outside.json")
    let outsideBytes = try Data(contentsOf: outside)

    #expect(box.take(launch: launch, now: start).fresh == [request])

    #expect(names(box) == strangers.kept)
    #expect(try Data(contentsOf: outside) == outsideBytes)
}

@Test func startupClearsOnlyThisBoxsOwnFiles() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let launch = UUID()
    for action in [UpdateNowRequest.Action.start, .cancel, .check] {
        try box.post(UpdateNowRequest(action: action, requestedAt: start, launchID: launch))
    }
    let strangers = try Strangers(in: box, now: Date())
    let outside = data.appendingPathComponent("outside.json")
    let outsideBytes = try Data(contentsOf: outside)

    box.clear()

    let ownFresh = Set(strangers.kept).subtracting(names(box))
    #expect(
        ownFresh.allSatisfy { $0.hasSuffix(".tmp") || $0.hasSuffix(".taken") }
    )
    #expect(ownFresh.count == 2)
    #expect(Set(names(box)) == Set(strangers.kept).subtracting(ownFresh))
    #expect(try Data(contentsOf: outside) == outsideBytes)
    #expect(box.take(launch: launch, now: Date()) == UpdateNowBox.Taken())
}

@Test func aFolderThatAlreadyHeldOtherFilesKeepsThem() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    try FileManager.default.createDirectory(
        at: box.folder,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o755]
    )
    let theirs = UUID().uuidString + ".json"
    try Data("someone else’s file".utf8).write(to: box.folder.appendingPathComponent(theirs))
    let launch = UUID()

    box.clear()
    #expect(box.take(launch: launch, now: start) == UpdateNowBox.Taken())
    #expect(throws: (any Error).self) {
        try box.post(UpdateNowRequest(action: .check, requestedAt: start, launchID: launch))
    }

    #expect(names(box) == [theirs])
    #expect(mode(box.folder.path) == 0o755)
}

@Test func aFolderThatIsNotPrivateIsNeverUsed() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let launch = UUID()
    let request = UpdateNowRequest(action: .start, requestedAt: start, launchID: launch)
    try box.post(request)

    chmod(box.folder.path, 0o755)
    #expect(box.take(launch: launch, now: start) == UpdateNowBox.Taken())
    #expect(throws: (any Error).self) {
        try box.post(UpdateNowRequest(action: .cancel, requestedAt: start, launchID: launch))
    }
    box.clear()
    #expect(names(box) == [request.id.uuidString + ".json"])

    chmod(box.folder.path, 0o700)
    #expect(box.take(launch: launch, now: start).fresh == [request])

    let elsewhere = try temporaryData()
    defer { try? FileManager.default.removeItem(at: elsewhere) }
    let real = elsewhere.appendingPathComponent(UpdateNowBox.folderName)
    try FileManager.default.createDirectory(
        at: real,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    let linkedData = try temporaryData()
    defer { try? FileManager.default.removeItem(at: linkedData) }
    let linkedBox = UpdateNowBox(dataDirectory: linkedData)
    try FileManager.default.createSymbolicLink(at: linkedBox.folder, withDestinationURL: real)
    #expect(throws: (any Error).self) { try linkedBox.post(request) }
    try UpdateNowBox(dataDirectory: elsewhere).post(request)
    #expect(linkedBox.take(launch: launch, now: start) == UpdateNowBox.Taken())
    #expect(
        UpdateNowBox(dataDirectory: elsewhere).take(launch: launch, now: start).fresh == [request]
    )
}

@Test func postsFromManyCommandsAtOnceAreEachTakenExactlyOnce() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let launch = UUID()
    let now = Date()
    let requests = (0..<64).map { _ in
        UpdateNowRequest(action: .check, requestedAt: now, launchID: launch)
    }
    let taken = Locked<[UUID]>([])
    let failures = Locked(0)
    DispatchQueue.concurrentPerform(iterations: requests.count + 8) { index in
        if index < requests.count {
            do { try box.post(requests[index]) } catch { failures.update { $0 += 1 } }
        } else {
            for _ in 0..<20 {
                let ids = box.take(launch: launch, now: Date()).fresh.map(\.id)
                taken.update { $0 += ids }
            }
        }
    }
    taken.update { $0 += box.take(launch: launch, now: Date()).fresh.map(\.id) }

    #expect(failures.value == 0)
    #expect(taken.value.count == requests.count)
    #expect(Set(taken.value) == Set(requests.map(\.id)))
    #expect(names(box).isEmpty)
}

private struct Responder: Sendable {
    let data: URL
    let launch: UUID
    let build: AppBuildStamp?
    let appPath: String

    func write(_ answers: [AppUpdateReport.Answer]) {
        var status = AppStatus(
            pid: getpid(),
            version: RecallVersion.current,
            accessibilityTrusted: true,
            state: .recording,
            writtenAt: Date(),
            appPath: appPath
        )
        status.launchID = launch
        status.buildStamp = build
        status.appUpdate = AppUpdateReport(
            phase: .available,
            line: "",
            requests: AppUpdateReport.requestsVersion,
            answers: answers.isEmpty ? nil : answers
        )
        try? AppStatusFile.write(status, in: data)
    }

    func serve(until done: Locked<Bool>, then stopped: Locked<Bool>) {
        let box = UpdateNowBox(dataDirectory: data)
        var answers: [AppUpdateReport.Answer] = []
        write(answers)
        while !done.value {
            for request in box.take(launch: launch, now: Date()).fresh {
                var answer = AppUpdateReport.Answer(
                    request: request.id,
                    outcome: .idle,
                    at: Date(),
                    running: false,
                    line: "No update was in progress."
                )
                if request.action == .check {
                    answer.outcome = .checked
                    answer.line = nil
                    answer.readiness = AppUpdateReport.Readiness(
                        signed: true,
                        schema: 10,
                        history: true,
                        historyBefore: request.historyBefore
                    )
                } else if request.action == .start {
                    answer.outcome = .refused
                    answer.line = "Busy."
                }
                answers = Array((answers + [answer]).suffix(8))
                write(answers)
            }
            usleep(2_000)
        }
        stopped.update { $0 = true }
    }
}

@Test func updateRequestsNeverLoseAPauseWrittenAtTheSameTime() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let control = RecordingControl(dataDirectory: data)
    try control.write(RecordingState())
    let build = AppBuildStamp(
        revision: String(repeating: "ab12", count: 10),
        verificationRevision: nil
    )
    let appPath = data.appendingPathComponent("Recall.app").path
    let responder = Responder(data: data, launch: UUID(), build: build, appPath: appPath)
    let done = Locked(false)
    let stopped = Locked(false)
    Thread { responder.serve(until: done, then: stopped) }.start()
    defer {
        done.update { $0 = true }
        #expect(waitUntil(30) { stopped.value })
    }
    try #require(waitUntil(30) { (try? AppStatusFile.read(in: data)) != nil })

    let rounds = 120
    let lost = Locked(0)
    let finished = Locked(false)
    let asked = Locked(false)
    let outcomes = Locked<[UpdateNowClient.Outcome]>([])
    let failures = Locked<[String]>([])
    let base = Date(timeIntervalSince1970: 1_900_000_000)
    let last = base.addingTimeInterval(TimeInterval(rounds - 1))
    Thread {
        var client = UpdateNowClient(directory: data, thisCopy: appPath, build: build)
        client.pause = { _ in usleep(1_000) }
        let deadline = Date().addingTimeInterval(120)
        while !finished.value || outcomes.value.count < 10, Date() < deadline {
            let mode: UpdateNowClient.Mode =
                outcomes.value.count.isMultiple(of: 2) ? .cancel : .update
            do {
                let outcome = try client.run(mode, wait: 1) { _ in }
                outcomes.update { $0.append(outcome) }
            } catch {
                failures.update { $0.append(String(describing: error)) }
                break
            }
        }
        asked.update { $0 = true }
    }.start()
    Thread {
        guard waitUntil(30, { !outcomes.value.isEmpty }) else {
            failures.update { $0.append("the command never answered") }
            finished.update { $0 = true }
            return
        }
        let control = RecordingControl(dataDirectory: data)
        for round in 0..<rounds {
            let until = base.addingTimeInterval(TimeInterval(round))
            _ = try? control.update {
                $0.paused = true
                $0.pausedUntil = until
            }
            usleep(1_500)
            let read = try? control.read()
            if read?.paused != true || read?.pausedUntil != until { lost.update { $0 += 1 } }
            if round < rounds - 1 { _ = try? control.update { $0.paused = false } }
            usleep(500)
        }
        finished.update { $0 = true }
    }.start()

    try #require(waitUntil(180) { finished.value && asked.value })
    #expect(failures.value.isEmpty)
    #expect(outcomes.value.count >= 10)
    #expect(lost.value == 0)
    #expect(
        outcomes.value.allSatisfy {
            $0 == UpdateNowClient.Outcome(succeeded: true, line: "No update was in progress.")
                || $0 == UpdateNowClient.Outcome(succeeded: false, line: "Busy.")
        }
    )
    let final = try control.read()
    #expect(final.paused)
    #expect(final.pausedUntil == last)
}

@Test func aRequestThatCannotBeSavedKeepsTheRealReasonAndLeavesNothing() throws {
    let data = try temporaryData()
    defer { try? FileManager.default.removeItem(at: data) }
    let box = UpdateNowBox(dataDirectory: data)
    let request = UpdateNowRequest(action: .start, requestedAt: start, launchID: UUID())
    let taken = request.id.uuidString + ".json"
    try box.post(UpdateNowRequest(action: .check, requestedAt: start, launchID: UUID()))
    box.clear()
    try FileManager.default.createDirectory(
        at: box.folder.appendingPathComponent(taken),
        withIntermediateDirectories: false
    )

    #expect(throws: POSIXError(.EISDIR)) { try box.post(request) }
    #expect(names(box) == [taken])
}
