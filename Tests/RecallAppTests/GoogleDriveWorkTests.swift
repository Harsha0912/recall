import Testing

@testable import RecallApp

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
