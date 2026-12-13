import AppKit
import Foundation
import RecallDrive
import RecallKit
import RecallStorage

@MainActor
final class DriveController {
    private let verificationCache = DriveVerificationCache()
    private let directory: URL
    private let show: (DriveMenu) -> Void
    private let oauth: DriveOAuth?
    private let session: DriveSession?
    private var settings: DriveSettings?
    private var invalidSettings = false
    private var cleanupOnHold = false
    private var work: Task<Void, Never>?
    private var deleting = 0
    private var nextRun = Date.distantPast

    var managesStorage: Bool {
        settings != nil || cleanupOnHold || invalidSettings || work != nil || deleting > 0
    }

    init(directory: URL, show: @escaping (DriveMenu) -> Void) {
        self.directory = directory
        self.show = show
        let value = Bundle.main.object(forInfoDictionaryKey: "RecallGoogleDriveClientID")
        if let id = value as? String, !id.isEmpty {
            let oauth = DriveOAuth(clientID: id)
            self.oauth = oauth
            session = DriveSession(
                credentials: DriveKeychain(clientID: id, directory: directory),
                refresh: oauth.refresh
            )
        } else {
            oauth = nil
            session = nil
        }
    }

    func reload() {
        do {
            cleanupOnHold = DriveSettings.cleanupOnHold(in: directory)
            settings = try DriveSettings.load(in: directory)
            invalidSettings = false
            update()
        } catch {
            invalidSettings = true
            update("Check Drive settings. Media cleanup is paused.")
        }
    }

    private func update(_ detail: String? = nil, busy: Bool = false) {
        show(
            DriveMenu(
                enabled: settings != nil,
                paused: settings?.paused == true,
                freeSpace: settings?.freeSpace == true,
                busy: busy,
                cleanupOnHold: cleanupOnHold,
                detail: detail
                    ?? (settings?.paused == true
                        ? "Sync paused"
                        : (settings == nil && cleanupOnHold ? "Local media cleanup paused" : nil))
            )
        )
    }

    func canRestore(_ file: String, context: CaptureContext) -> Bool {
        guard let settings, !settings.paused, !invalidSettings, session != nil,
            directory.standardizedFileURL.path == context.dataDirectory.standardizedFileURL.path
        else { return false }
        return DriveSync.hasReceipt(for: file, settings: settings, directory: directory)
    }

    func restore(_ file: String, context: CaptureContext) async throws {
        try Task.checkCancellation()
        guard let session, let choice = settings, canRestore(file, context: context),
            work == nil, deleting == 0
        else { throw DriveSessionError.setup }
        update("Restoring recording…", busy: true)
        let transfer = Task {
            try Task.checkCancellation()
            let drive = DriveClient { try await session.accessToken() }
            let account = try await drive.accountID()
            guard choice.matches(account) else { throw DriveSessionError.accountChanged }
            try Task.checkCancellation()
            let sync = DriveSync(
                drive: drive,
                database: context.database,
                mediaFiles: context.mediaFiles,
                accountID: account,
                verificationCache: verificationCache
            )
            try await sync.restore(file)
        }
        work = Task {
            await withTaskCancellationHandler {
                _ = await transfer.result
            } onCancel: {
                transfer.cancel()
            }
        }
        defer { work = nil }
        do {
            try await withTaskCancellationHandler {
                try await transfer.value
            } onCancel: {
                transfer.cancel()
            }
            nextRun = Date().addingTimeInterval(30 * 60)
            update("Recording restored.")
        } catch {
            update(error is CancellationError ? nil : Self.message(error))
            throw error
        }
    }

    func cancel() { work?.cancel() }

    func interruptForDeletion() async {
        deleting += 1
        work?.cancel()
        await work?.value
    }

    func deletionFinished() {
        deleting -= 1
        nextRun = .distantPast
    }

    func tick(context: CaptureContext, now: Date) {
        guard settings?.paused == false, now >= nextRun, work == nil, deleting == 0 else { return }
        nextRun = now.addingTimeInterval(30 * 60)
        run(.sync, context: context, app: nil)
    }

    func handle(_ command: DriveAction, context: CaptureContext, app: AppDelegate) {
        if command == .cancel {
            cancel()
            return
        }
        guard work == nil, !invalidSettings, deleting == 0 else { return }
        if app.isRetentionRunning {
            update("Media cleanup is in progress. Try again shortly.")
            return
        }
        if command == .connect && oauth == nil {
            let alert = NSAlert()
            alert.messageText = "Google Drive is not configured in this build"
            alert.informativeText =
                "Use a build with Recall’s Google Desktop client ID. Your recordings are still local."
            NSApp.activate()
            alert.runModal()
            return
        }
        if let prompt = DrivePrompt.forAction(command, savingSpace: settings?.freeSpace == true),
            !prompt.confirm()
        {
            return
        }
        guard !app.awayGate.isAway, app.context?.database.moments === context.database.moments
        else { return }
        if command == .cleanup {
            guard settings == nil, cleanupOnHold else { return }
            do {
                try DriveSettings.resumeCleanup(in: directory)
                reload()
            } catch { update("Could not resume cleanup.") }
            return
        }
        run(command, context: context, app: app)
    }

    private func run(_ action: DriveAction, context: CaptureContext, app: AppDelegate?) {
        guard let session, let oauth else {
            update("This build needs a Google Drive client ID.")
            return
        }
        update(action == .connect ? "Waiting for Google sign-in…" : "Working…", busy: true)
        work = Task { [weak self] in
            guard let self else { return }
            defer { work = nil }
            var authorizing = action == .connect
            do {
                try Task.checkCancellation()
                let drive = DriveClient { try await session.accessToken() }
                if action == .connect, let app {
                    try await signIn(oauth, session, app)
                    authorizing = false
                }
                guard var choice = settings else { throw DriveSessionError.setup }
                switch action {
                case .pause, .resume, .space, .restore, .disconnect:
                    if action == .space { choice.freeSpace.toggle() }
                    if action == .pause { choice.paused = true }
                    if action == .resume { choice.paused = false }
                    if action == .restore || action == .disconnect { choice.freeSpace = false }
                    if action == .disconnect { choice.paused = true }
                    try choice.save(in: directory)
                    settings = choice
                    if action == .pause || (action == .space && !choice.freeSpace) {
                        update()
                        return
                    }
                default: break
                }
                try Task.checkCancellation()
                let account = try await drive.accountID()
                guard choice.matches(account) else { throw DriveSessionError.accountChanged }
                let sync = DriveSync(
                    drive: drive,
                    database: context.database,
                    mediaFiles: context.mediaFiles,
                    accountID: account,
                    verificationCache: verificationCache
                )
                _ = try await DriveRemovals.flush(
                    drive: drive,
                    directory: directory,
                    accountID: account,
                    database: context.database
                )
                if action == .restore || action == .disconnect {
                    update("Restoring recordings…", busy: true)
                    let count = try await sync.restoreAll()
                    try Task.checkCancellation()
                    if action == .disconnect {
                        try DriveSettings.holdCleanup(in: directory)
                        cleanupOnHold = true
                        _ = try await DriveRemovals.flush(
                            drive: drive,
                            directory: directory,
                            accountID: account,
                            database: context.database
                        )
                        try Task.checkCancellation()
                        try DriveRemovals.finishDisconnect(
                            database: context.database,
                            directory: directory,
                            accountID: account
                        )
                        settings = nil
                        let previous: String?
                        do { previous = try await session.disconnect() } catch {
                            update("Sync stopped. Revoke Recall access in your Google Account.")
                            return
                        }
                        if let previous {
                            do { try await oauth.revoke(previous) } catch {
                                update(
                                    "Disconnected locally. Revoke access in your Google Account."
                                )
                                return
                            }
                        }
                        update()
                    } else {
                        update("Restored \(count) files. Space saving is off.")
                    }
                    return
                }
                update("Syncing encrypted recordings…", busy: true)
                nextRun = Date().addingTimeInterval(30 * 60)
                let result: ArchiveReport
                do {
                    result = try await sync.run(freeSpace: choice.freeSpace)
                } catch {
                    if !Task.isCancelled {
                        _ = try? await DriveRemovals.flush(
                            drive: drive,
                            directory: directory,
                            accountID: account,
                            database: context.database
                        )
                    }
                    throw error
                }
                _ = try await DriveRemovals.flush(
                    drive: drive,
                    directory: directory,
                    accountID: account,
                    database: context.database
                )
                try Task.checkCancellation()
                if result.errors.isEmpty {
                    let total = result.uploaded.count + result.alreadyThere.count
                    let size = ByteCountFormatter.string(
                        fromByteCount: result.freedBytes,
                        countStyle: .file
                    )
                    let note = result.freedBytes > 0 ? " · \(size) freed" : ""
                    update(
                        "\(total) files synced at \(Date().formatted(date: .omitted, time: .shortened))\(note)"
                    )
                } else {
                    update("\(result.errors.count) files need attention. Retry sync.")
                }
            } catch {
                nextRun = Date().addingTimeInterval(15 * 60)
                let message = Task.isCancelled ? "Sync cancelled." : Self.message(error)
                if authorizing {
                    update(message + " Close Google sign-in before resuming recording.")
                } else {
                    update(message)
                }
            }
        }
    }

    private func signIn(_ oauth: DriveOAuth, _ session: DriveSession, _ app: AppDelegate)
        async throws
    {
        guard let sources = app.sources else { throw DriveSessionError.setup }
        let control = app.controller.control
        await sources.setDriveSignInPaused(true, control: control)
        do {
            try Task.checkCancellation()
            guard !app.awayGate.isAway else { throw CancellationError() }
            let grant = try await oauth.authorize { url in NSWorkspace.shared.open(url) }
            try await finishSignIn(grant, session: session)
        } catch {
            do { try app.controller.perform(.pause) } catch {
                throw DriveSessionError.setup
            }
            await sources.setDriveSignInPaused(false, control: control)
            throw error
        }
        await sources.setDriveSignInPaused(false, control: control)
    }

    private func finishSignIn(_ grant: DriveTokens, session: DriveSession) async throws {
        try Task.checkCancellation()
        let account = try await DriveClient { grant.accessToken }.accountID()
        try Task.checkCancellation()
        if let settings, !settings.matches(account) { throw DriveSessionError.accountChanged }
        var choice = settings ?? DriveSettings(accountID: account)
        choice.paused = false
        try await session.connect(grant)
        do {
            try Task.checkCancellation()
            try choice.save(in: directory)
        } catch {
            _ = try? await session.disconnect()
            throw error
        }
        settings = choice
    }

    static func message(_ error: any Error) -> String {
        switch error {
        case DriveError.signedOut: "Sign in to Google Drive again."
        case DriveError.driveFull: "Google Drive is full. Make space and retry."
        case DriveSessionError.accountChanged:
            "Use the original Drive account for these recordings."
        case DriveSessionError.keychain: "Unlock your Keychain and retry."
        case DriveSessionError.setup: "Check Google Drive setup."
        case let callback as DriveLoopbackError: callback.description
        default: "Sync incomplete. Check your connection and available space."
        }
    }
}

private struct DrivePrompt {
    var title: String
    var body: String
    var button: String

    static func forAction(_ action: DriveAction, savingSpace: Bool) -> Self? {
        switch action {
        case .connect:
            Self(
                title: "Sync encrypted recordings to Google Drive?",
                body:
                    "Recall will sync existing and new encrypted video and transcribed audio to its hidden Drive folder. Google can see file dates, types and sizes. Your search index, transcripts and keys stay on this Mac.\n\nSync pauses automatic media cleanup. Deletions queue for the next successful sync. Local copies stay until you choose to save space.\n\nRecording pauses during sign-in. If interrupted, close the sign-in tab before resuming recording.",
                button: "Continue with Google"
            )
        case .cleanup:
            Self(
                title: "Resume local media cleanup?",
                body:
                    "Recall can delete restored media that is older than your retention limits or exceeds your storage budget. Existing Drive copies will stay disconnected.",
                button: "Resume cleanup"
            )
        case .space where !savingSpace:
            Self(
                title: "Save space on this Mac?",
                body:
                    "After 24 hours, Recall can remove local media only after downloading and checking its encrypted copy. Search stays local. Restore files before playback. Keep this Mac’s database and Keychain. Without them the copies cannot be used.",
                button: "Save space"
            )
        case .restore, .disconnect:
            Self(
                title: action == .restore ? "Restore all recordings?" : "Restore and disconnect?",
                body:
                    "Space saving will stop. Make sure this Mac has room for missing recordings. Pending deletions run first. Other Drive copies stay there.",
                button: action == .restore ? "Restore" : "Restore and disconnect"
            )
        default: nil
        }
    }

    @MainActor
    func confirm() -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}
