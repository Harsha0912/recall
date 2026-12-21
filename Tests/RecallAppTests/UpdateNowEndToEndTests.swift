import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallApp
@testable import RecallKit

private let copy = "/recall-update-now-test/end-to-end/Recall.app"
private let target = "9.9.9"

@MainActor
private final class SparkleStandIn: UpdateEngine {
    var answer: Bool?
    var canCheckForUpdates = true
    var automaticallyChecksForUpdates = false
    var automaticallyDownloadsUpdates = false
    var begins = 0
    var cancels = 0
    var step = 0
    var live = false
    weak var owner: AppUpdater?

    var holdsUpdateNowSession: Bool { live }

    func start() throws {}

    func checkForUpdates() {}

    func beginUpdateNow() -> Bool {
        guard !live else { return false }
        begins += 1
        step = 1
        live = true
        return true
    }

    func cancelUpdateNow() {
        cancels += 1
        step = -1
    }

    func advance(relaunch: @escaping () -> Void) {
        guard let owner else { return }
        switch step {
        case -1:
            step = 0
            live = false
            owner.updateNowSessionClosed()
        case 1:
            let offer = UpdateOffer(
                version: target,
                bytes: 1_000_000,
                downloaded: false,
                informationOnly: false,
                majorUpgrade: false
            )
            step = owner.updateNowFound(offer) == .install ? 2 : 0
        case 2:
            step = 3
            _ = owner.postponeRelaunch(version: target, relaunch: relaunch)
        default:
            break
        }
    }
}

@MainActor
private final class Machine {
    struct Launch {
        let pid: Int32
        let id: UUID
        let version: String
        let stamp: AppBuildStamp?
        let updater: AppUpdater
        let engine: SparkleStandIn
        let desk: UpdateNowDesk
    }

    let data: URL
    let firstStamp = AppBuildStamp(
        revision: String(repeating: "abcd1234", count: 5),
        verificationRevision: nil
    )
    let nextStamp = AppBuildStamp(
        revision: String(repeating: "2468ace0", count: 5),
        verificationRevision: nil
    )
    var now = Date()
    var alive: Set<Int32> = []
    var scheduled: [(at: Date, work: @MainActor @Sendable () -> Void)] = []
    var relaunchAt: Date?
    var quitAfter: TimeInterval = 0
    var quitAt: Date?
    var idle: TimeInterval = 999
    var whenChecked: (() -> Void)?
    var beforePoll: (() -> Void)?
    var nextLibrary: RecallDatabase?
    var launch: Launch?
    var all: [Launch] = []

    init(library: RecallDatabase?) throws {
        data = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-now-e2e-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(
            at: data,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        try RecordingControl(dataDirectory: data).write(RecordingState())
        open(pid: 5100, version: RecallVersion.current, stamp: firstStamp, library: library)
        try write()
    }

    func remove() {
        try? FileManager.default.removeItem(at: data)
    }

    private func open(pid: Int32, version: String, stamp: AppBuildStamp?, library: RecallDatabase?)
    {
        let engine = SparkleStandIn()
        let updater = AppUpdater(
            availability: .ready(feed: URL(fileURLWithPath: "/")),
            clock: { [unowned self] in self.now }
        ) { _ in engine }
        engine.owner = updater
        updater.mayStart = { true }
        updater.appWait = { nil }
        updater.idleSeconds = { [unowned self] in self.idle }
        updater.interacting = { false }
        updater.verifySigning = { $0(.eligible(team: "TEST")) }
        updater.freeBytes = { 8 * 1024 * 1024 * 1024 }
        updater.measureLibrary = { cutoff, done in
            done(
                library.flatMap { database in
                    try? UpdateLibraryProof(
                        schema: database.schemaVersion(),
                        history: database.holdsHistory(before: cutoff)
                    )
                }
            )
        }
        updater.after = { [unowned self] delay, work in
            self.scheduled.append((self.now + delay, work))
        }
        let id = UUID()
        let desk = UpdateNowDesk(box: UpdateNowBox(dataDirectory: data), launch: id)
        desk.box.clear()
        let opened = Launch(
            pid: pid,
            id: id,
            version: version,
            stamp: stamp,
            updater: updater,
            engine: engine,
            desk: desk
        )
        launch = opened
        all.append(opened)
        alive.insert(pid)
        scheduled = []
    }

    func write() throws {
        guard let launch, alive.contains(launch.pid) else { return }
        let control = try RecordingControl(dataDirectory: data).read()
        var status = AppStatus(
            pid: launch.pid,
            version: launch.version,
            accessibilityTrusted: true,
            state: control.paused ? .paused : .recording,
            writtenAt: now,
            appPath: copy
        )
        status.launchID = launch.id
        status.buildStamp = launch.stamp
        status.appUpdate = AppUpdateMenuState(launch.updater, info: [:]).report(at: now)
        try AppStatusFile.write(status, in: data)
    }

    func tick(_ seconds: TimeInterval) {
        now += seconds
        guard let current = launch else { return }
        if !alive.contains(current.pid) {
            guard let at = relaunchAt, now >= at else { return }
            relaunchAt = nil
            open(pid: current.pid + 1, version: target, stamp: nextStamp, library: nextLibrary)
            try? write()
            return
        }
        if let at = quitAt, now >= at {
            quitAt = nil
            alive.remove(current.pid)
            relaunchAt = now + 5
            return
        }
        let due = scheduled.filter { $0.at <= now }
        scheduled.removeAll { $0.at <= now }
        for item in due { item.work() }
        if let hook = beforePoll {
            beforePoll = nil
            hook()
        }
        let taken = current.desk.poll(updater: current.updater) { [unowned self] in self.now }
        let pid = current.pid
        current.engine.advance { [unowned self] in
            guard self.quitAfter > 0 else {
                self.alive.remove(pid)
                self.relaunchAt = self.now + 5
                return
            }
            self.quitAt = self.now + self.quitAfter
        }
        current.updater.tick()
        try? write()
        if taken.fresh.contains(where: { $0.action == .check }), let hook = whenChecked {
            whenChecked = nil
            hook()
            try? write()
        }
    }

    func client() -> UpdateNowClient {
        var client = UpdateNowClient(directory: data, thisCopy: copy, build: firstStamp)
        client.clock = { [unowned self] in self.now }
        client.pause = { [unowned self] in self.tick($0) }
        client.isRunning = { [unowned self] in self.alive.contains($0) }
        return client
    }
}

private func library(at folder: URL, recordedAt date: Date) throws -> RecallDatabase {
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    try database.moments.insert(
        Moment(
            timestamp: date,
            appName: "Editor",
            bundleID: "example.Editor",
            windowTitle: "Generated",
            text: "Generated note",
            source: .accessibility
        )
    )
    return database
}

@MainActor
struct UpdateNowEndToEndTests {
    @Test func theCommandUpdatesThroughTheAppAndConfirmsTheSameLibrary() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-now-library-" + UUID().uuidString.prefix(8))
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try library(at: folder, recordedAt: Date().addingTimeInterval(-7_200))
        let machine = try Machine(library: database)
        defer { machine.remove() }
        machine.nextLibrary = database
        var said: [String] = []

        let outcome = try machine.client().run(.update, wait: 600) { said.append($0) }

        #expect(outcome.succeeded)
        #expect(
            outcome.line
                == "Recall \(target) is running from the same copy. Its library reopened on schema \(try database.schemaVersion()) and still holds history recorded before the update. "
                + UpdateNowClient.reconnect
        )
        #expect(said.contains { $0.hasPrefix("Recall restarts in a few seconds to install") })
        #expect(machine.all.count == 2)
        #expect(machine.all[0].engine.begins == 1)
        #expect(machine.all[0].updater.answers.count == 2)
        #expect(machine.all[1].updater.answers.count == 1)
        #expect(machine.all[1].updater.nowStep == nil)
        #expect(machine.all[1].engine.begins == 0)
        #expect(machine.all.allSatisfy { $0.updater.consent == .undecided })
    }

    @Test func aCancelAfterTheHandoffIsRefusedToTheCommand() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-now-library-" + UUID().uuidString.prefix(8))
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try library(at: folder, recordedAt: Date().addingTimeInterval(-7_200))
        let machine = try Machine(library: database)
        defer { machine.remove() }
        machine.nextLibrary = database
        machine.quitAfter = 5

        let started = try machine.client().run(.update, wait: 0) { _ in }
        #expect(!started.succeeded)
        #expect(started.line.hasPrefix("Still updating"))
        let limit = machine.now + 60
        while machine.now < limit, machine.all[0].updater.nowStep != .handedOff(target) {
            machine.tick(0.5)
        }
        #expect(machine.all[0].updater.nowStep == .handedOff(target))

        let canceled = try machine.client().run(.cancel, wait: 600) { _ in }

        #expect(
            canceled
                == UpdateNowClient.Outcome(
                    succeeded: false,
                    line: "Recall is restarting now to install \(target). It’s too late to cancel."
                )
        )
        #expect(machine.all[0].engine.cancels == 0)
        #expect(machine.all[0].updater.answers.count == 3)
        for _ in 0..<40 { machine.tick(0.5) }
        #expect(machine.all.count == 2)
    }

    @Test func noInstallIsRequestedWhileTheLibraryIsNotOpen() throws {
        let machine = try Machine(library: nil)
        defer { machine.remove() }

        let outcome = try machine.client().run(.update, wait: 600) { _ in }

        #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: UpdateNowClient.unready))
        #expect(machine.all.count == 1)
        #expect(machine.all[0].engine.begins == 0)
        #expect(machine.all[0].updater.nowStep == nil)
        #expect(machine.all[0].updater.answers.count == 1)
        #expect(try RecordingControl(dataDirectory: machine.data).read() == RecordingState())
        #expect(
            (try? FileManager.default.contentsOfDirectory(
                atPath: UpdateNowBox(dataDirectory: machine.data).folder.path
            ))?.filter { $0 != UpdateNowBox.lockName } == []
        )
        #expect(machine.alive.count == 1)
    }

    @Test func aFreshLibraryAfterTheRestartIsNotTakenForTheOldOne() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-now-library-" + UUID().uuidString.prefix(8))
        let fresh = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-now-library-" + UUID().uuidString.prefix(8))
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: fresh)
        }
        let database = try library(at: folder, recordedAt: Date().addingTimeInterval(-7_200))
        let machine = try Machine(library: database)
        defer { machine.remove() }
        machine.nextLibrary = try library(at: fresh, recordedAt: Date().addingTimeInterval(60))

        let outcome = try machine.client().run(.update, wait: 600) { _ in }

        #expect(!outcome.succeeded)
        #expect(outcome.line.contains("no longer shows history recorded before the update"))
        #expect(machine.all.count == 2)
    }

    @Test(arguments: [UpdateNowClient.Mode.update, .follow], [false, true])
    func aSecondRequestNeverUndoesACancelThatLandsWhileItAsks(
        mode: UpdateNowClient.Mode,
        throughTheCommand: Bool
    ) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-now-library-" + UUID().uuidString.prefix(8))
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try library(at: folder, recordedAt: Date().addingTimeInterval(-7_200))
        let machine = try Machine(library: database)
        defer { machine.remove() }
        machine.nextLibrary = database
        machine.idle = 0

        let first = try machine.client().run(.update, wait: 5) { _ in }
        #expect(first.line.hasPrefix("Still updating"))
        let app = machine.all[0]
        #expect(app.updater.nowStep == .waiting(target))
        let canceledLine = UpdateNowResult.canceled(installsOnQuit: target).line
        var nested: UpdateNowClient.Outcome?
        machine.whenChecked = {
            if throughTheCommand {
                nested = try? machine.client().run(.cancel, wait: 600) { _ in }
            } else {
                app.updater.cancelUpdateNow()
            }
        }

        let second = try machine.client().run(mode, wait: 600) { _ in }

        #expect(second == UpdateNowClient.Outcome(succeeded: false, line: canceledLine))
        if throughTheCommand {
            #expect(nested == UpdateNowClient.Outcome(succeeded: true, line: canceledLine))
        }
        machine.idle = 999
        for _ in 0..<85 { machine.tick(0.5) }
        #expect(machine.all.count == 1)
        #expect(machine.alive.contains(app.pid))
        #expect(app.engine.begins == 1)
        #expect(app.updater.nowStep == nil)
        #expect(app.updater.waitingFor == .restartChoice)

        let again = try machine.client().run(.update, wait: 600) { _ in }

        #expect(again.succeeded)
        #expect(machine.all.count == 2)
        #expect(app.engine.begins == 1)
    }

    @Test func twoCommandsAskingAtOnceStartOnlyOneUpdate() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-now-library-" + UUID().uuidString.prefix(8))
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try library(at: folder, recordedAt: Date().addingTimeInterval(-7_200))
        let machine = try Machine(library: database)
        defer { machine.remove() }
        machine.nextLibrary = database
        machine.idle = 0
        var other: UpdateNowClient.Outcome?
        machine.whenChecked = {
            other = try? machine.client().run(.update, wait: 2) { _ in }
        }

        let outcome = try machine.client().run(.update, wait: 600) { _ in }

        #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: AppUpdater.changedLine))
        #expect(other?.line.hasPrefix("Still updating") == true)
        #expect(machine.all[0].engine.begins == 1)
        #expect(machine.all[0].updater.nowStep == .waiting(target))
    }

    @Test func aTimeoutAfterTheHandoffNeverOffersToCancel() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-now-library-" + UUID().uuidString.prefix(8))
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try library(at: folder, recordedAt: Date().addingTimeInterval(-7_200))
        let machine = try Machine(library: database)
        defer { machine.remove() }
        machine.nextLibrary = database
        machine.quitAfter = 20

        let outcome = try machine.client().run(.update, wait: 12) { _ in }

        #expect(machine.all[0].updater.nowStep == .handedOff(target))
        #expect(!outcome.succeeded)
        #expect(
            outcome.line
                == "Still restarting: Recall is restarting now to install \(target). It’s too late to cancel. Run `recall status` in a minute to see the new version."
        )
        #expect(!outcome.line.contains("--cancel"))
    }

    @Test(arguments: [false, true])
    func aCancelSentWhileIdleNeverStopsAMenuUpdateThatStartsBeforeItArrives(
        afterACanceledUpdate: Bool
    ) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-now-library-" + UUID().uuidString.prefix(8))
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try library(at: folder, recordedAt: Date().addingTimeInterval(-7_200))
        let machine = try Machine(library: database)
        defer { machine.remove() }
        machine.nextLibrary = database
        let app = machine.all[0]
        var cancels = 0
        if afterACanceledUpdate {
            machine.idle = 0
            let first = try machine.client().run(.update, wait: 5) { _ in }
            #expect(first.line.hasPrefix("Still updating"))
            let canceled = try machine.client().run(.cancel, wait: 600) { _ in }
            #expect(canceled.succeeded)
            cancels = 1
            for _ in 0..<4 { machine.tick(0.5) }
            let held = try machine.client().run(.cancel, wait: 600) { _ in }
            #expect(
                held
                    == UpdateNowClient.Outcome(
                        succeeded: false,
                        line:
                            "Nothing is running to cancel. Recall \(target) is downloaded and may install when you quit Recall."
                    )
            )
            machine.idle = 999
        } else {
            let idle = try machine.client().run(.cancel, wait: 600) { _ in }
            #expect(
                idle == UpdateNowClient.Outcome(succeeded: true, line: "No update was in progress.")
            )
        }
        let seen = app.updater.nowSession
        #expect(app.updater.nowStep == nil)
        machine.beforePoll = { app.updater.updateNow(from: .menu) }

        let outcome = try machine.client().run(.cancel, wait: 600) { _ in }

        #expect(
            outcome == UpdateNowClient.Outcome(succeeded: false, line: AppUpdater.otherSessionLine)
        )
        #expect(app.engine.cancels == cancels)
        #expect(app.updater.nowSession != seen)
        #expect(app.updater.nowStep != nil)
        for _ in 0..<60 { machine.tick(0.5) }
        #expect(machine.all.count == 2)
    }
}
