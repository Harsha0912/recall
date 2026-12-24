import Foundation
import RecallKit
import RecallStorage
import Testing
import os

@testable import RecallApp

private let damaged = StorageError.sqlite(code: 11, message: "database disk image is malformed")

private func stopped() -> MenuState {
    var state = MenuState()
    state.isDatabaseOpen = true
    state.lastTick = .recording
    state.savingStopped = SavingStop(since: Date(timeIntervalSince1970: 1_800_000_000))
    return state
}

private func database() throws -> (RecallDatabase, URL) {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-broken-history-\(UUID().uuidString)")
    return (try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()), folder)
}

@Test func theMenuIconAndStatusSayThatNothingIsSaved() throws {
    var state = stopped()
    let message = try #require(state.savingStopped?.message)
    #expect(state.menuStatus == "Not Saving")
    #expect(state.menuWarning?.title == "Review Status…")
    #expect(StatusIconModel(state: state).glyph == .error)
    #expect(StatusIconModel(state: state).tooltip == message)
    #expect(state.stateLine == message)
    #expect(state.appStatus.state == .error)
    #expect(message.contains("Quit Recall and open it again"))
    #expect(message.contains("Leave Recall’s data folder as it is."))

    state.control.paused = true
    #expect(state.menuStatus == "Not Saving")
    state.lastTick = .failed("\(damaged)")
    #expect(state.stateLine == message)
}

@Test(arguments: [false, true])
func aRecorderThatHasNotStoppedYetIsNamed(paused: Bool) {
    var state = stopped()
    state.control.paused = paused
    state.stillClosing = ["Audio"]
    #expect(state.menuStatus == "Not Saving • Still Closing a Recorder")
    #expect(state.stateLine.contains("Still closing: Sound recording."))
}

@Test func untilEveryRecorderHasStoppedTheMenuSaysStopping() {
    var state = stopped()
    state.savingStopped = SavingStop()
    #expect(state.menuStatus == "Not Saving • Stopping…")
    #expect(state.stateLine.hasPrefix("Recall is stopping the recording."))
    #expect(!state.stateLine.contains("stopped"))
}

@Test func aLostHistoryAndAQuitThatWaitsGoFirst() {
    var state = stopped()
    state.quitCleanupPending = true
    #expect(state.menuStatus.contains("Remote Cleanup Pending"))
    state.quitCleanupPending = false
    state.markDatabaseLost()
    #expect(state.menuStatus == "Database Unavailable")
    #expect(state.stateLine.contains("deleted or replaced"))
    state.historyRestored()
    #expect(state.savingStopped == nil)
}

@MainActor
@Test func recordingStopsOnlyWhenTheHistoryIsReallyBroken() async throws {
    let (database, folder) = try database()
    defer { try? FileManager.default.removeItem(at: folder) }
    let broken = BrokenHistory()
    var stops = 0
    func look(isBroken: Bool, stopping: Bool = true) async -> Bool {
        let task = broken.look(
            at: database,
            canNoLongerSave: { _ in isBroken },
            stop: {
                stops += 1
                return stopping
            }
        )
        await task?.value
        return task != nil
    }

    #expect(await !look(isBroken: true))
    for code: Int32 in [5, 6, 10, 13, 14] {
        database.noteFailedSave(StorageError.sqlite(code: code, message: "x"))
    }
    database.noteFailedSave(CocoaError(.fileWriteOutOfSpace))
    database.noteFailedSave(CancellationError())
    #expect(await !look(isBroken: true))
    #expect(stops == 0)

    database.noteFailedSave(damaged)
    #expect(await look(isBroken: false))
    #expect(await !look(isBroken: true))
    #expect(stops == 0)
    #expect(!broken.needsNotice)

    database.noteFailedSave(damaged)
    #expect(await look(isBroken: true, stopping: false))
    #expect(stops == 1)
    #expect(!broken.needsNotice)

    database.noteFailedSave(damaged)
    #expect(await look(isBroken: true))
    #expect(stops == 2)
    #expect(broken.needsNotice)
    broken.noticeShown()
    #expect(!broken.needsNotice)
}

@MainActor
@Test func theStatusFileStaysFreshAfterTheStop() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-broken-status-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let writer = AppStatusWriter(
        dataDirectory: folder,
        logger: Logger(),
        readPermissions: {
            PermissionReport(
                accessibility: .granted,
                screenRecording: .granted,
                microphone: .granted
            )
        },
        readLoginItem: { .disabled }
    )
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    writer.write(stopped(), now: start)
    writer.refreshStartupIfDue(stopped(), now: start + AppStatus.heartbeat)
    let status = try #require(try AppStatusFile.read(in: folder))
    #expect(status.writtenAt == start + AppStatus.heartbeat)
    #expect(status.state == .error)
}
