struct GoogleDriveWork {
    var isRetentionRunning = false
    var isBackUpRunning = false
    var isTurningOff = false

    var canStartRetentionOrBackUp: Bool {
        !isRetentionRunning && !isBackUpRunning && !isTurningOff
    }

    var canTurnOff: Bool {
        !isRetentionRunning && !isBackUpRunning
    }
}
