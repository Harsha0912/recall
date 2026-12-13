import AppKit
import RecallDrive
import RecallKit
import RecallStorage

extension AppDelegate {
    static let googleSignInTimeout: Duration = .seconds(300)
    static let googleDriveKey = "keepsOldMediaOnGoogleDrive"
    static let signInAgainNote =
        "Sign in to Google Drive again. Old recordings stay on this Mac until you do."

    var keepsOldMediaOnGoogleDrive: Bool {
        get { UserDefaults.standard.bool(forKey: Self.googleDriveKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.googleDriveKey) }
    }

    func setUpGoogleDrive() {
        guard let client = GoogleClient.fromInfo(Bundle.main.infoDictionary) else { return }
        googleDrive = (client, DriveSession(client: client, vault: .keychain()))
        Task { await showGoogleDrive(note: nil) }
    }

    func showGoogleDrive(note: String?) async {
        guard let session = googleDrive?.session else { return }
        let signedIn = (try? await session.isSignedIn()) == true
        let isOn = keepsOldMediaOnGoogleDrive
        let needsSignIn = isOn && !signedIn
        let status = GoogleDriveStatus(
            isOn: isOn,
            needsSignIn: needsSignIn,
            note: note ?? (needsSignIn ? Self.signInAgainNote : nil)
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

    func runRetention(_ job: RetentionJob, drive: DriveSession?, media: MediaFolder) async throws
        -> RetentionReport?
    {
        guard let drive, keepsOldMediaOnGoogleDrive else {
            return try await Task.detached { try job.run() }.value
        }
        guard (try? await drive.isSignedIn()) == true else {
            await showGoogleDrive(note: nil)
            return nil
        }
        let archiver = MediaArchiver(
            drive: DriveClient(accessToken: { try await drive.accessToken() }),
            mediaFolder: media
        )
        let result = try await Task.detached { try await archiver.runRetention(job) }.value
        logger.log("google drive: \(result.archive.summary, privacy: .public)")
        let note =
            result.retention == nil
            ? "Google Drive did not take the old recordings, so they stay on this Mac for now."
            : nil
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

    private func signInToGoogleDrive(_ client: GoogleClient, _ session: DriveSession) {
        guard googleSignIn == nil else { return }
        googleSignIn = Task {
            var note: String?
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
                keepsOldMediaOnGoogleDrive = true
                logger.log("google drive: signed in")
            } catch is CancellationError {
                note = "Google sign-in was not finished in time. Try again."
            } catch {
                logger.error("google drive sign-in: \(String(describing: error), privacy: .public)")
                note = "Google sign-in failed: \(error)"
            }
            googleSignIn = nil
            await showGoogleDrive(note: note)
        }
    }

    private func turnOffGoogleDrive(_ session: DriveSession) {
        let alert = NSAlert()
        alert.messageText = "Stop keeping old video and audio on Google Drive?"
        alert.informativeText =
            "Recall signs out of Google. From now on, old recordings are deleted from this "
            + "Mac without a copy. The copies already on Drive stay there unless you delete "
            + "them, and deleting them cannot be undone."
        alert.addButton(withTitle: "Turn Off, Keep Copies")
        alert.addButton(withTitle: "Turn Off, Delete Copies").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let answer = alert.runModal()
        guard answer != .alertThirdButtonReturn else { return }
        let deleteCopies = answer == .alertSecondButtonReturn
        Task {
            var note: String?
            do {
                if deleteCopies {
                    let drive = DriveClient(accessToken: { try await session.accessToken() })
                    for file in try await drive.list() {
                        try await drive.delete(id: file.id)
                    }
                }
                keepsOldMediaOnGoogleDrive = false
                try await session.signOut()
                logger.log("google drive: signed out, deleted copies \(deleteCopies)")
            } catch {
                let reason = String(describing: error)
                logger.error("google drive turn off: \(reason, privacy: .public)")
                note = "Recall could not turn off Google Drive: \(error)"
            }
            await showGoogleDrive(note: note)
        }
    }
}
