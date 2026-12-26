enum CallStop: String, Sendable {
    case noPermission = "Screen Recording is not allowed"
    case notConfirmed = "the call was not confirmed in time"
    case paused = "Recall was paused, locked or stopped"
    case notRunning = "the call app is not in the list of running apps"
    case runningChanged = "the running app has a different ID or is listed twice"
    case notShared = "the call app is not in the screen recording list"
    case sharedWithoutID = "the call app has no ID in the screen recording list"
    case sharedChanged = "the call app has a different ID in the screen recording list"
    case sharedTwice = "the call app is twice in the screen recording list"
    case everySound = "a privacy check muted every sound"
    case window = "a privacy check muted the call app"
    case excluded = "the call app is excluded"
    case checkFailed = "the privacy check failed or took too long"
    case filterNotApplied = "macOS did not apply the recording filter"
    case recording = "the recording itself stopped"

    static func inRunningList(_ app: ListedApp, _ running: [ListedApp]) -> CallStop? {
        let entries = running.filter { $0.processID == app.processID }
        guard entries != [app] else { return nil }
        return entries.isEmpty ? .notRunning : .runningChanged
    }

    static func inRecordingList(_ app: ListedApp, _ listed: [ListedApp]) -> CallStop? {
        let entries = listed.filter { $0.processID == app.processID }
        guard entries != [app] else { return nil }
        guard let entry = entries.first else { return .notShared }
        guard entries.count == 1 else { return .sharedTwice }
        return entry.bundleID.isEmpty ? .sharedWithoutID : .sharedChanged
    }
}

extension AudioSilence {
    var findingsForEverySound: [String] {
        let handled = Set(whilePlaying.map(\.bundleID))
        return sortedFindings { !handled.contains($0) }
    }

    func findings(for app: ListedApp) -> [String] {
        sortedFindings {
            !SystemAudioExclusions.processIDs(
                running: [(app.processID, app.bundleID)],
                silenced: [$0]
            ).isEmpty
        }
    }

    func mayClearUp(for app: ListedApp) -> Bool {
        func covers(_ bundleID: String) -> Bool {
            !SystemAudioExclusions.processIDs(
                running: [(app.processID, app.bundleID)],
                silenced: [bundleID]
            ).isEmpty
        }
        guard !bundleIDs.contains(where: covers) else { return false }
        let muting = whilePlaying.map(\.bundleID).filter(covers)
        guard everything ? everySoundUnreadOnly : !muting.isEmpty else { return false }
        return muting.allSatisfy(unreadOnly.contains)
    }

    private func sortedFindings(from isWanted: (String) -> Bool) -> [String] {
        findings.filter { isWanted($0.key) }.flatMap(\.value).sorted()
    }
}
