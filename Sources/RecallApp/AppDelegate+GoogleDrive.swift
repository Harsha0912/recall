import AppKit
import RecallDrive
import RecallKit
import RecallStorage

extension AppDelegate {
    static let googleSignInTimeout: Duration = .seconds(300)
    nonisolated static let googleBackUpInterval: TimeInterval = 15 * 60
    static let googleBackUpSettle: TimeInterval = 5 * 60
    static let forgetFailedNote =
        "Recall could not delete the Drive copies of recordings you deleted, "
        + "so Google Drive stays on. Try again soon."

    static let signInOpenNote =
        "Recall is still waiting for the Google sign-in page in your browser. "
        + "Finishing there turns Google Drive on. To remove the sign-in instead, close that page "
        + "and try again in five minutes."

    nonisolated static let badCopyNote =
        "Some recordings do not match their copy on Google Drive, or have an incomplete or "
        + "duplicate copy there, so they are not counted as backed up. They stay on this Mac."

    nonisolated static func backUpNote(after report: ArchiveReport, showing current: String?)
        -> String?
    {
        guard report.badCopies.isEmpty else { return badCopyNote }
        return current == badCopyNote && report.unchecked.isEmpty ? nil : current
    }

    nonisolated static func retentionNote(after report: ArchiveReport, showing current: String?)
        -> String?
    {
        guard report.errors.isEmpty else {
            return "Some old recordings could not be checked on Google Drive, "
                + "so they stay on this Mac."
        }
        return current == badCopyNote ? current : nil
    }

    var keepsOldMediaOnGoogleDrive: Bool {
        GoogleDriveSwitch.isOn(in: dataDirectory)
    }

    var googleDriveWork: GoogleDriveWork {
        GoogleDriveWork(
            isRetentionRunning: isRetentionRunning,
            isBackUpRunning: isGoogleBackUpRunning,
            isTurningOff: isTurningOffGoogleDrive
        )
    }

    func setUpGoogleDrive() {
        guard let client = GoogleClient.fromInfo(Bundle.main.infoDictionary) else { return }
        googleDrive = (client, DriveSession(client: client, vault: .keychain()))
        Task { await showGoogleDrive(note: nil) }
    }

    func showGoogleDrive(
        note: String?,
        details: String? = nil,
        asksToSignIn: Bool? = nil,
        removalFailed: Bool = false
    ) async {
        guard let session = googleDrive?.session else { return }
        let signedIn = try? await session.isSignedIn()
        let asked = controller.state.googleDrive?.asksToSignIn == true
        let status = GoogleDriveStatus.current(
            isOn: keepsOldMediaOnGoogleDrive,
            isSignedIn: signedIn,
            asksToSignIn: asksToSignIn ?? asked,
            removalFailed: removalFailed,
            note: note,
            details: details
        )
        controller.update { $0.googleDrive = status }
    }

    func toggleGoogleDrive() {
        guard let drive = googleDrive else { return }
        if keepsOldMediaOnGoogleDrive {
            turnOffGoogleDrive(drive.session)
        } else {
            signInToGoogleDrive(drive.client, drive.session)
        }
    }

    func signInToGoogleDriveAgain() {
        guard let drive = googleDrive else { return }
        signInToGoogleDrive(drive.client, drive.session)
    }

    func backUpToGoogleDriveIfDue(now: Date = Date()) {
        guard keepsOldMediaOnGoogleDrive, let session = googleDrive?.session, let context,
            googleDriveWork.canStartRetentionOrBackUp, googleBackUp.isDue(now: now)
        else { return }
        googleBackUp.markRun(at: now)
        isGoogleBackUpRunning = true
        let database = context.database
        let archiver = MediaArchiver(
            drive: DriveClient(accessToken: { try await session.accessToken() }),
            mediaFolder: MediaFolder(dataDirectory: context.dataDirectory)
        )
        let cutoff = now.addingTimeInterval(-Self.googleBackUpSettle)
        Task {
            defer { isGoogleBackUpRunning = false }
            guard (try? await session.isSignedIn()) == true else { return }
            do {
                let report = try await Task.detached {
                    try await archiver.backUp(database, finishedBefore: cutoff)
                }.value
                let failures = report.errors.count
                let summary = report.summary
                logger.log(
                    "google drive backup: \(failures) errors; \(summary, privacy: .private)"
                )
                let shown = controller.state.googleDrive?.note
                let note = Self.backUpNote(after: report, showing: shown)
                if note != shown { await showGoogleDrive(note: note) }
            } catch {
                let reason = String(describing: error)
                logger.error("google drive backup: \(reason, privacy: .private)")
            }
        }
    }

    func runRetention(_ job: RetentionJob, drive: DriveSession?, media: MediaFolder) async throws
        -> RetentionReport
    {
        guard keepsOldMediaOnGoogleDrive else {
            return try await Task.detached { try job.run() }.value
        }
        guard let drive, (try? await drive.isSignedIn()) == true else {
            await showGoogleDrive(note: nil)
            return try await Task.detached { try job.run(keepsMedia: true) }.value
        }
        let archiver = MediaArchiver(
            drive: DriveClient(accessToken: { try await drive.accessToken() }),
            mediaFolder: media
        )
        let result = try await Task.detached { try await archiver.offload(job) }.value
        let failures = result.archive.errors.count
        let summary = result.archive.summary
        logger.log("google drive: \(failures) errors; \(summary, privacy: .private)")
        let shown = controller.state.googleDrive?.note
        let note = Self.retentionNote(after: result.archive, showing: shown)
        await showGoogleDrive(note: note)
        return result.retention
    }

    func googleDriveRestorer(media: MediaFolder) -> MediaRestorer? {
        guard keepsOldMediaOnGoogleDrive, let session = googleDrive?.session else { return nil }
        return MediaRestorer(
            drive: DriveClient(accessToken: { try await session.accessToken() }),
            mediaFolder: media
        )
    }

    func removeGoogleSignIn() {
        guard let session = googleDrive?.session, !isTurningOffGoogleDrive,
            !keepsOldMediaOnGoogleDrive
        else { return }
        guard googleSignIn == nil else {
            Task { await showGoogleDrive(note: Self.signInOpenNote) }
            return
        }
        Task {
            var problem: DriveProblem?
            do {
                try await session.signOut()
                logger.log("google drive: removed the sign-in")
            } catch {
                logger.error(
                    "google drive sign-in removal: \(String(describing: error), privacy: .private)"
                )
                problem = DriveProblem(removingSignIn: error)
            }
            await showGoogleDrive(
                note: problem?.note,
                details: problem?.details,
                removalFailed: problem?.removalFailed == true
            )
        }
    }

    private func signInToGoogleDrive(_ client: GoogleClient, _ session: DriveSession) {
        guard googleSignIn == nil else { return }
        googleSignIn = Task {
            var note: String?
            var details: String?
            do {
                let receiver = try await SignInReceiver()
                defer { receiver.stop() }
                let timer = Task {
                    try await Task.sleep(for: Self.googleSignInTimeout)
                    receiver.stop()
                }
                defer { timer.cancel() }
                let signIn = GoogleSignIn(client: client, redirect: receiver.redirect)
                _ = NSWorkspace.shared.open(try signIn.authorizationURL())
                try await session.finishSignIn(signIn, callback: try await receiver.callback())
                try GoogleDriveSwitch.set(true, in: dataDirectory)
                logger.log("google drive: signed in")
            } catch is CancellationError {
                note = "Google sign-in was not finished in time. Try again."
                let isSignedIn = try? await session.isSignedIn()
                if !keepsOldMediaOnGoogleDrive, isSignedIn != false {
                    note =
                        "Google sign-in was not finished in time. "
                        + GoogleDriveStatus.leftover(isSignedIn: isSignedIn)
                }
            } catch {
                logger.error("google drive sign-in: \(String(describing: error), privacy: .public)")
                let problem = DriveProblem(
                    signingIn: error,
                    isOn: keepsOldMediaOnGoogleDrive,
                    isSignedIn: try? await session.isSignedIn()
                )
                note = problem.note
                details = problem.details
            }
            googleSignIn = nil
            await showGoogleDrive(
                note: note,
                details: details,
                asksToSignIn: note == nil ? false : nil
            )
        }
    }

    private func turnOffGoogleDrive(_ session: DriveSession) {
        guard !isTurningOffGoogleDrive else { return }
        guard googleDriveWork.canTurnOff else {
            showGoogleDriveBusy()
            return
        }
        isTurningOffGoogleDrive = true
        let alert = NSAlert()
        alert.messageText = "Stop keeping old video and audio on Google Drive?"
        alert.informativeText =
            "Recall signs out of Google. From now on, old recordings are deleted from this "
            + "Mac without a copy. The copies already on Drive stay there unless you delete "
            + "them. Recordings that are only on Drive can no longer be played once their "
            + "copies are deleted, and deleting them cannot be undone."
        alert.addButton(withTitle: "Turn Off, Keep Copies")
        alert.addButton(withTitle: "Turn Off, Delete Copies").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let answer = alert.runModal()
        guard answer != .alertThirdButtonReturn else {
            isTurningOffGoogleDrive = false
            return
        }
        guard googleDriveWork.canTurnOff else {
            isTurningOffGoogleDrive = false
            showGoogleDriveBusy()
            return
        }
        let deleteCopies = answer == .alertSecondButtonReturn
        Task {
            defer { isTurningOffGoogleDrive = false }
            var note: String?
            var details: String?
            var asksToSignIn: Bool?
            var removalFailed = false
            var step = DriveProblem.TurnOffStep.starting
            do {
                let drive = DriveClient(accessToken: { try await session.accessToken() })
                if deleteCopies {
                    let pending = try DriveForgetList.loadPending(in: dataDirectory)
                    let files = try await drive.list()
                    step = .deletingCopies
                    for file in files {
                        try await drive.delete(id: file.id)
                    }
                    try DriveForgetList.remove(pending, in: dataDirectory)
                } else {
                    let media = MediaFolder(dataDirectory: dataDirectory)
                    let archiver = MediaArchiver(drive: drive, mediaFolder: media)
                    let report = try await archiver.forgetPending()
                    guard report.errors.isEmpty else {
                        let failures = report.errors.count
                        let text = report.errors.joined(separator: "; ")
                        logger.error(
                            "google drive turn off: \(failures) failed; \(text, privacy: .private)"
                        )
                        await showGoogleDrive(
                            note: Self.forgetFailedNote,
                            details: DriveProblem.details(forFailedCopies: report.errors)
                        )
                        return
                    }
                }
                guard try DriveForgetList.turnOffIfEmpty(in: dataDirectory) else {
                    await showGoogleDrive(note: Self.forgetFailedNote)
                    return
                }
                step = .signingOut
                try await session.signOut()
                logger.log("google drive: signed out, deleted copies \(deleteCopies)")
            } catch {
                let reason = String(describing: error)
                logger.error("google drive turn off: \(reason, privacy: .private)")
                let problem = DriveProblem(
                    turningOff: error,
                    step: step,
                    isOn: keepsOldMediaOnGoogleDrive
                )
                note = problem.note
                details = problem.details
                asksToSignIn = problem.asksToSignIn ? true : nil
                removalFailed = problem.removalFailed
            }
            await showGoogleDrive(
                note: note,
                details: details,
                asksToSignIn: asksToSignIn,
                removalFailed: removalFailed
            )
        }
    }

    private func showGoogleDriveBusy() {
        let note = "Recall is copying recordings to Google Drive. Try again soon."
        Task { await showGoogleDrive(note: note) }
    }
}
