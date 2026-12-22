import Testing

@testable import RecallApp
@testable import RecallKit

@Test func googleDriveCannotBeTurnedOffWhileRetentionOrBackUpRuns() {
    #expect(GoogleDriveWork().canTurnOff)
    #expect(!GoogleDriveWork(isRetentionRunning: true).canTurnOff)
    #expect(!GoogleDriveWork(isBackUpRunning: true).canTurnOff)
}

@Test func retentionAndBackUpDoNotStartWhileGoogleDriveIsTurningOff() {
    #expect(GoogleDriveWork().canStartRetentionOrBackUp)
    #expect(!GoogleDriveWork(isTurningOff: true).canStartRetentionOrBackUp)
    #expect(!GoogleDriveWork(isRetentionRunning: true).canStartRetentionOrBackUp)
    #expect(!GoogleDriveWork(isBackUpRunning: true).canStartRetentionOrBackUp)
}

@Test func aBadDriveCopyShowsANoteUntilEveryCopyIsRight() {
    let note = AppDelegate.badCopyNote
    let bad = ArchiveReport(badCopies: ["a.enc"])
    let waiting = ArchiveReport(unchecked: ["a.enc"])
    let clean = ArchiveReport(alreadyThere: ["a.enc"])

    #expect(AppDelegate.backUpNote(after: bad, showing: nil) == note)
    #expect(AppDelegate.backUpNote(after: waiting, showing: note) == note)
    #expect(AppDelegate.backUpNote(after: clean, showing: note) == nil)
    #expect(AppDelegate.backUpNote(after: clean, showing: "Drive is full.") == "Drive is full.")
    #expect(AppDelegate.backUpNote(after: clean, showing: nil) == nil)
}

@Test func aCleanRetentionRunKeepsTheBadCopyNoteAndClearsOthers() {
    let note = AppDelegate.badCopyNote
    let clean = ArchiveReport()
    let failed = ArchiveReport(errors: ["a.enc: failed"])

    #expect(AppDelegate.retentionNote(after: clean, showing: note) == note)
    #expect(AppDelegate.retentionNote(after: clean, showing: "Drive is full.") == nil)
    #expect(AppDelegate.retentionNote(after: clean, showing: nil) == nil)
    #expect(
        AppDelegate.retentionNote(after: failed, showing: note)
            == "Some old recordings could not be checked on Google Drive, so they stay on this Mac."
    )
}
