import Foundation
import Testing

@testable import RecallDrive
@testable import RecallKit
@testable import RecallStorage

@MainActor
private final class Google {
    var isSignedIn = false
    var answers: [Result<DriveAccount, any Error>] = []
    var signInFailure: (any Error)?
    var closesAfterSignIn = false
    private(set) var isWindowOpen = true
    private(set) var pagesOpened = 0

    func open(again: Bool = false) async throws -> DriveAccount {
        try await GoogleConnection.open(
            again: again,
            isSignedIn: { isSignedIn },
            signIn: {
                pagesOpened += 1
                if let signInFailure { throw signInFailure }
            },
            account: {
                if closesAfterSignIn { isWindowOpen = false }
                return try answers.removeFirst().get()
            },
            isStillWanted: { isWindowOpen }
        )
    }
}

@Suite struct BackupDecisionTests {
    private let mine = DriveAccount(id: "mine", limit: nil, usage: 0, name: "me@example.com")

    @MainActor @Test func googleIsAskedForTheAccountBeforeItCountsAsConnected() async throws {
        let google = Google()
        google.isSignedIn = true
        google.answers = [.success(mine)]
        #expect(try await google.open() == mine)
        #expect(google.pagesOpened == 0)

        google.answers = [.failure(DriveError.signedOut), .success(mine)]
        #expect(try await google.open() == mine)
        #expect(google.pagesOpened == 1)

        google.answers = [.failure(URLError(.notConnectedToInternet))]
        await #expect(throws: URLError.self) { _ = try await google.open() }
        #expect(google.pagesOpened == 1)

        google.isSignedIn = false
        google.answers = [.failure(DriveError.signedOut)]
        await #expect(throws: DriveError.signedOut) { _ = try await google.open() }
        #expect(google.pagesOpened == 2)
    }

    @MainActor @Test func nothingIsConnectedOnceTheWindowIsClosed() async {
        for isSignedIn in [false, true] {
            let google = Google()
            google.isSignedIn = isSignedIn
            google.answers = [.success(mine)]
            google.closesAfterSignIn = true
            await #expect(throws: CancellationError.self) { _ = try await google.open() }
        }
    }

    @Test func aDamagedBackupIsTurnedOffWithItsOwnQuestion() {
        let question = FullBackupStatus.turnOffWithDamagedRecords
        #expect(question.contains("can’t remove the copy on Google Drive"))
        #expect(question.contains(FullBackupStatus.leavingTheCopy))
        #expect(question.contains(FullBackupStatus.deletingTheCopyYourself))
        #expect(!question.contains("removes this Mac’s backup"))
    }

    @MainActor @Test func anotherAccountIsAskedForAlsoWhileSignedIn() async throws {
        let google = Google()
        google.isSignedIn = true
        google.answers = [.success(mine)]
        #expect(try await google.open(again: true) == mine)
        #expect(google.pagesOpened == 1)
        google.signInFailure = CancellationError()
        await #expect(throws: CancellationError.self) { _ = try await google.open(again: true) }
    }

    @Test func recallSignsOutOnlyWhenNothingUsesTheSignIn() {
        func maySignOut(
            isBackupOn: Bool = false,
            keepsArchive: Bool = false,
            isWindowOpen: Bool = false,
            hasOlderBackup: Bool? = false
        ) -> Bool {
            GoogleConnection.maySignOut(
                isBackupOn: isBackupOn,
                keepsArchive: keepsArchive,
                isWindowOpen: isWindowOpen,
                hasOlderBackup: hasOlderBackup
            )
        }
        #expect(maySignOut())
        #expect(!maySignOut(isBackupOn: true))
        #expect(!maySignOut(keepsArchive: true))
        #expect(!maySignOut(isWindowOpen: true))
        #expect(!maySignOut(hasOlderBackup: true))
        #expect(!maySignOut(hasOlderBackup: nil))
    }

    @Test func turningOffAnswersEachProblemInItsOwnWay() {
        func answer(_ error: any Error, isTurningOff: Bool = true) -> TurnOffAnswer {
            TurnOffAnswer(error, isTurningOff: isTurningOff)
        }
        #expect(answer(FullBackupError.off) == .isOff)
        #expect(answer(HistoryBackupError.anotherIsRunning) == .tryLater)
        #expect(answer(HistoryBackupError.backupNotFound) == .backupNotFound)
        let count = FullBackupError.onlyOnDrive(3)
        #expect(answer(count, isTurningOff: false) == .question(count.description))
        for isTurningOff in [false, true] {
            #expect(
                answer(FullBackupError.otherAccount, isTurningOff: isTurningOff)
                    == .unreachable(FullBackupError.otherAccount.description)
            )
            #expect(
                answer(DriveError.signedOut, isTurningOff: isTurningOff)
                    == .unreachable(DriveError.signedOut.description)
            )
        }
        guard case .cannotRemove(let damaged) = answer(HistoryBackupError.tablesDamaged) else {
            Issue.record("Damaged records must not be tried again")
            return
        }
        #expect(damaged.hasPrefix(HistoryBackupError.tablesDamaged.description))
        #expect(damaged.contains(FullBackupStatus.leavingTheCopy))
        #expect(damaged.contains(FullBackupStatus.deletingTheCopyYourself))
        guard case .failed(let title, let text) = answer(URLError(.timedOut)) else {
            Issue.record("A lost connection must be told")
            return
        }
        #expect(title == "Backups have stopped" && text.contains("keeps trying"))
        guard case .failed(let early, let said) = answer(URLError(.timedOut), isTurningOff: false)
        else {
            Issue.record("A lost connection must be told")
            return
        }
        #expect(early == "Recall couldn’t turn off the backup")
        #expect(said.contains("nothing was removed"))
    }

    @Test func aBackupThatIsAlreadyOnIsNotCalledOff() {
        for error in [FullBackupError.alreadyOn, .turningOff] {
            #expect(FullBackup.whyNotStarted(error) == error.description)
        }
        let offline = FullBackup.whyNotStarted(URLError(.timedOut))
        #expect(offline.hasPrefix("The backup is still off, and nothing was sent."))
        #expect(offline.hasSuffix("Recall could not reach Google Drive."))
    }

    @Test func theNeededAccountIsTheOneTheHistoryCameFrom() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-account-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(FullBackup.neededAccount(in: folder) == nil)
        try RestoredBackup(account: "old", backup: UUID()).save(in: folder)
        #expect(FullBackup.neededAccount(in: folder) == "old")
        try FullBackupState.change(in: folder) { state in
            state = FullBackupState(account: "new", lockedKeys: Data(), turnedOnAt: Date())
        }
        #expect(FullBackup.neededAccount(in: folder) == "new")
    }
}
