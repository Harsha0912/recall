import AppKit
import Observation
import RecallKit
import RecallStorage
import SwiftUI

struct RestoreSettings: Equatable {
    var hasBackup = false
    var isBackupOn = false
    var keepsRecordings = false
}

extension RestoreSettings {
    init(in dataDirectory: URL) {
        let file = dataDirectory.appendingPathComponent(FullBackupState.fileName)
        hasBackup = FileManager.default.fileExists(atPath: file.path)
        isBackupOn = (try? FullBackupState.load(in: dataDirectory))?.isTurningOff == false
        keepsRecordings = GoogleDriveSwitch.isOn(in: dataDirectory)
    }
}

@MainActor @Observable
final class FullRestoreModel {
    enum Step: Equatable {
        case intro, signingIn, code, choosing([BackupChoice], unreadable: Int), restoring
        case done(RestoredHistory), turningOn, finished(isBackingUp: Bool)
        case stillOn(RestoredHistory)
    }

    private(set) var step = Step.intro
    private(set) var problem: String?
    private(set) var turnedOffBackup = false
    private(set) var keepsRecordings = false
    var typed = ""
    private var code: RecoveryCode?
    private var hadBackup = false

    private let signIn: () async throws -> Void
    private let restore: (RecoveryCode, UUID?) async throws -> RestoredHistory
    private let keepBackingUp: (RecoveryCode) async throws -> Void
    private let settings: () -> RestoreSettings

    init(
        signIn: @escaping () async throws -> Void,
        restore: @escaping (RecoveryCode, UUID?) async throws -> RestoredHistory,
        keepBackingUp: @escaping (RecoveryCode) async throws -> Void,
        settings: @escaping () -> RestoreSettings = { RestoreSettings() }
    ) {
        self.signIn = signIn
        self.restore = restore
        self.keepBackingUp = keepBackingUp
        self.settings = settings
    }

    var isBusy: Bool { [.signingIn, .restoring, .turningOn].contains(step) }

    var hasRestored: Bool {
        switch step {
        case .done, .turningOn, .finished, .stillOn: true
        default: false
        }
    }

    func start() async {
        guard step == .intro else { return }
        problem = nil
        step = .signingIn
        do {
            try await signIn()
            step = .code
        } catch {
            problem = "Google sign-in didn’t finish. Try again."
            step = .intro
        }
    }

    func useCode() async {
        guard step == .code else { return }
        do {
            code = try RecoveryCode(typed: typed)
        } catch {
            problem = "\(error)"
            return
        }
        await run(choosing: nil)
    }

    func choose(_ id: UUID) async {
        guard case .choosing = step else { return }
        await run(choosing: id)
    }

    private func run(choosing choice: UUID?) async {
        guard let code else { return }
        problem = nil
        step = .restoring
        if settings().hasBackup { hadBackup = true }
        do {
            let restored = try await restore(code, choice)
            typed = ""
            let now = settings()
            turnedOffBackup = hadBackup && !now.hasBackup
            keepsRecordings = now.keepsRecordings
            if now.isBackupOn {
                self.code = nil
                step = .stillOn(restored)
            } else {
                step = .done(restored)
            }
        } catch HistoryBackupError.severalHistories(let choices, let unreadable) {
            step = .choosing(choices, unreadable: unreadable)
        } catch {
            problem = plainText(error)
            step = .code
        }
    }

    private func plainText(_ error: any Error) -> String {
        if let error = error as? RestoredHistoryNotOpen { return error.description }
        return FullBackup.plainText(error)
    }

    func finish(keepingBackup: Bool) async {
        guard case .done(let restored) = step else { return }
        problem = nil
        guard keepingBackup, let code else {
            self.code = nil
            step = .finished(isBackingUp: false)
            return
        }
        step = .turningOn
        do {
            try await keepBackingUp(code)
            self.code = nil
            step = .finished(isBackingUp: true)
        } catch {
            problem = "Your history is back, but the backup is off. \(plainText(error))"
            step = .done(restored)
        }
    }
}

struct FullRestoreView: View {
    @Bindable var model: FullRestoreModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Restore Your History").font(.title2).bold()
            switch model.step {
            case .intro, .signingIn: intro
            case .code: code
            case .choosing(let choices, let unreadable): choosing(choices, unreadable)
            case .restoring: restoring
            case .done(let restored): done(restored)
            case .stillOn(let restored): stillOn(restored)
            case .turningOn: ProgressView("Turning on the backup…")
            case .finished(let isBackingUp): finished(isBackingUp)
            }
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var intro: some View {
        Group {
            text(
                "You need the Google account that holds the backup and your recovery code. "
                    + "Recall downloads and checks everything before it changes this Mac."
            )
            problem
            HStack {
                if model.isBusy {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in in your browser.")
                }
                Spacer()
                Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
                Button("Continue with Google") { Task { await model.start() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isBusy)
            }
        }
    }

    private var code: some View {
        Group {
            text("Type your recovery code.")
            TextField("Recovery code", text: $model.typed)
                .font(.body.monospaced())
                .autocorrectionDisabled()
                .onSubmit { Task { await model.useCode() } }
            problem
            HStack {
                Spacer()
                Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
                Button("Restore") { Task { await model.useCode() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.typed.isEmpty)
            }
        }
    }

    private func choosing(_ choices: [BackupChoice], _ unreadable: Int) -> some View {
        Group {
            text(
                "This account holds more than one history. Something you deleted on one Mac can "
                    + "still be in the history from another."
            )
            ForEach(choices) { choice in
                HStack {
                    VStack(alignment: .leading) {
                        Text(choice.madeAt.formatted(date: .abbreviated, time: .shortened))
                        Text(choice.bytes.formatted(.byteCount(style: .file)))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Restore This One") { Task { await model.choose(choice.id) } }
                }
                .accessibilityElement(children: .combine)
            }
            if unreadable > 0 {
                text("\(unreadable) more can’t be read.").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
            }
        }
    }

    private var restoring: some View {
        Group {
            ProgressView("Downloading and checking your history…")
            text("This can take a while. Keep this Mac awake and online.")
                .foregroundStyle(.secondary)
        }
    }

    private func done(_ restored: RestoredHistory) -> some View {
        Group {
            text(Self.result(restored))
            if restored.madeAt != nil {
                text(
                    "Video and audio stay on Google Drive and play from there. Browser video that "
                        + "Recall saved without an address was never uploaded, so it isn’t included."
                )
            }
            if model.turnedOffBackup {
                text(
                    "Back Up Everything was still set up from before, and restoring turned it off. "
                        + "If it sent a backup to Google Drive, that copy may still be there. "
                        + "Someone with that Google account and its recovery code could restore it."
                )
            }
            text(Self.question(keepsRecordings: model.keepsRecordings))
            problem
            HStack {
                Spacer()
                Button("Not Now") { Task { await model.finish(keepingBackup: false) } }
                Button("Back Up This Mac") { Task { await model.finish(keepingBackup: true) } }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func stillOn(_ restored: RestoredHistory) -> some View {
        Group {
            text(Self.result(restored))
            text(
                "Back Up Everything was already on for this history, so it stays on with the code "
                    + "you saved when you turned it on. If that backup is in another Google "
                    + "account, sign in to that one in Settings → Storage. You can turn it off there "
                    + "too."
            )
            HStack {
                Spacer()
                Button("Done", action: onClose).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func finished(_ isBackingUp: Bool) -> some View {
        Group {
            text(
                isBackingUp
                    ? "Your history is back, and this Mac is backing up with the same code."
                    : Self.leftOff(keepsRecordings: model.keepsRecordings)
            )
            HStack {
                Spacer()
                Button("Done", action: onClose).keyboardShortcut(.defaultAction)
            }
        }
    }

    @ViewBuilder private var problem: some View {
        if let problem = model.problem {
            text(problem).foregroundStyle(.red)
        }
    }

    private func text(_ text: String) -> some View {
        Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
    }

    static func question(keepsRecordings: Bool) -> String {
        "Back up this Mac too? Until its first backup finishes, something you delete here can still "
            + "be in an older one. "
            + (keepsRecordings
                ? "If you choose Not Now, new video and audio still go to Google Drive, because "
                    + "your older ones may be only there. You can turn that off in Settings → "
                    + "Storage."
                : "Backing up also sends all finished video and audio to Google Drive.")
    }

    static func leftOff(keepsRecordings: Bool) -> String {
        "Your history is back. Text and database backups are off on this Mac. "
            + (keepsRecordings
                ? "New video and audio still go to Google Drive. You can change both in Settings → "
                    + "Storage."
                : "You can turn them on in Settings → Storage.")
    }

    static func result(_ restored: RestoredHistory) -> String {
        guard let madeAt = restored.madeAt else {
            return "Recall found your history already on this Mac and unlocked it."
        }
        let when = madeAt.formatted(date: .abbreviated, time: .shortened)
        var text = "Your history is back, up to \(when)."
        if restored.deletionsReplayed > 0 {
            text += " What you deleted after that stays deleted."
        }
        if restored.damagedBackups > 0 {
            text += " A newer backup was damaged, so Recall used this one."
        }
        return text
    }
}
