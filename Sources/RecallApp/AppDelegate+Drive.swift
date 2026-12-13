import AppKit
import RecallDrive
import RecallKit

extension AppDelegate {
    static func makeDriveSession() -> DriveSession? {
        guard let client = GoogleClient.fromInfo(Bundle.main.infoDictionary) else { return nil }
        return DriveSession(client: client, vault: .keychain())
    }

    func refreshDriveSwitch() {
        guard let session = driveSession else { return }
        Task {
            var signedIn = false
            do {
                signedIn = try await session.isSignedIn()
            } catch {
                logger.error("drive: \(String(describing: error), privacy: .public)")
            }
            controller.update { $0.isDriveSignedIn = signedIn }
        }
    }

    func toggleDrive() {
        guard let session = driveSession,
            let client = GoogleClient.fromInfo(Bundle.main.infoDictionary)
        else { return }
        guard !isDriveBusy else {
            if let page = driveSignInPage { NSWorkspace.shared.open(page) }
            return
        }
        if controller.state.isDriveSignedIn == true {
            signOutOfDrive(session)
        } else {
            signInToDrive(session, client: client)
        }
    }

    private func signInToDrive(_ session: DriveSession, client: GoogleClient) {
        isDriveBusy = true
        Task {
            defer {
                isDriveBusy = false
                driveSignInPage = nil
            }
            do {
                let receiver = try await SignInReceiver()
                defer { receiver.stop() }
                let timeout = Task {
                    try await Task.sleep(for: .seconds(300))
                    receiver.stop()
                }
                defer { timeout.cancel() }
                let signIn = GoogleSignIn(client: client, redirect: receiver.redirect)
                let page = try signIn.authorizationURL()
                driveSignInPage = page
                NSWorkspace.shared.open(page)
                let callback = try await receiver.callback()
                try await session.finishSignIn(signIn, callback: callback)
                logger.log("drive: signed in")
            } catch {
                logger.error("drive sign-in: \(String(describing: error), privacy: .public)")
                DriveDialogs.showProblem("Recall could not sign in to Google Drive", error)
            }
            refreshDriveSwitch()
        }
    }

    private func signOutOfDrive(_ session: DriveSession) {
        guard let deleteCopies = DriveDialogs.askToDeleteCopies() else { return }
        isDriveBusy = true
        Task {
            defer { isDriveBusy = false }
            do {
                if deleteCopies {
                    let drive = DriveClient(accessToken: { try await session.accessToken() })
                    for file in try await drive.list() {
                        try await drive.delete(id: file.id)
                    }
                }
                try await session.signOut()
                logger.log("drive: signed out, deleted copies \(deleteCopies)")
            } catch {
                logger.error("drive sign-out: \(String(describing: error), privacy: .public)")
                DriveDialogs.showProblem("Recall could not sign out of Google Drive", error)
            }
            refreshDriveSwitch()
        }
    }
}
