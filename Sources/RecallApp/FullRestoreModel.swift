import AppKit
import Observation
import RecallKit
import RecallStorage
import SwiftUI

struct RestoreSettings: Equatable {
    var hasBackup = false
    var isBackupOn = false
    var olderArchive: String?
}

extension RestoreSettings {
    init(in dataDirectory: URL) {
        let file = dataDirectory.appendingPathComponent(FullBackupState.fileName)
        hasBackup = FileManager.default.fileExists(atPath: file.path)
        isBackupOn = (try? FullBackupState.load(in: dataDirectory))?.isTurningOff == false
        olderArchive = RestoreText.olderArchive(in: dataDirectory)
    }
}

@MainActor @Observable
final class FullRestoreModel {
    enum Step: Equatable {
        case notConnected, connecting, code, choosing([BackupChoice], unreadable: Int), restoring
        case done(RestoredHistory), stillOn(RestoredHistory), turningOn, backingUp
    }

    private(set) var step = Step.notConnected
    private(set) var problem: String?
    private(set) var turnedOffBackup = false
    private(set) var notPlaying: Int?
    private(set) var isFromDrive = false
    private(set) var withoutWords: Int?
    private(set) var olderArchive: String?
    private(set) var account: String?
    var typed = ""
    private var code: RecoveryCode?
    private var hadBackup = false

    private let signIn: () async throws -> Void
    private let restore: (RecoveryCode, UUID?) async throws -> RestoredHistory
    private let countNotPlaying: () async -> Int?
    private let keepBackingUp: (RecoveryCode) async throws -> Void
    private let settings: () -> RestoreSettings
    private let accountName: () -> String?
    private let countWithoutWords: () async -> Int?

    init(
        signIn: @escaping () async throws -> Void,
        restore: @escaping (RecoveryCode, UUID?) async throws -> RestoredHistory,
        countNotPlaying: @escaping () async -> Int? = { nil },
        keepBackingUp: @escaping (RecoveryCode) async throws -> Void,
        settings: @escaping () -> RestoreSettings = { RestoreSettings() },
        accountName: @escaping () -> String? = { nil },
        countWithoutWords: @escaping () async -> Int? = { 0 }
    ) {
        self.signIn = signIn
        self.restore = restore
        self.countNotPlaying = countNotPlaying
        self.keepBackingUp = keepBackingUp
        self.settings = settings
        self.accountName = accountName
        self.countWithoutWords = countWithoutWords
    }

    var isBusy: Bool { [.connecting, .restoring, .turningOn].contains(step) }

    var hasRestored: Bool {
        switch step {
        case .done, .stillOn, .turningOn, .backingUp: true
        default: false
        }
    }

    func connect() async {
        guard step == .notConnected else { return }
        problem = nil
        step = .connecting
        do {
            try await signIn()
            account = accountName()
            step = .code
        } catch {
            problem = "Google Drive isn’t connected yet. Nothing has changed."
            step = .notConnected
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
            isFromDrive = restored.madeAt != nil
            notPlaying = await countNotPlaying()
            withoutWords =
                restored.madeAt == nil ? await countWithoutWords() : restored.clipsWithoutWords
            typed = ""
            let now = settings()
            turnedOffBackup = hadBackup && !now.hasBackup
            olderArchive = now.olderArchive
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

    func backUp() async {
        guard case .done(let restored) = step, let code else { return }
        problem = nil
        step = .turningOn
        do {
            try await keepBackingUp(code)
            self.code = nil
            step = .backingUp
        } catch {
            problem = "Your history is back, but the backup is off. \(plainText(error))"
            step = .done(restored)
        }
    }
}

struct FullRestoreView: View {
    @Bindable var model: FullRestoreModel
    @FocusState private var isTyping: Bool
    var roomForText = Self.roomForText(onScreen: NSScreen.main?.visibleFrame.height)
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Restore Your History").font(.title2).bold()
            if let note = FullBackupStatus.experimental { text(note).bold() }
            switch model.step {
            case .notConnected, .connecting: connect
            case .code: code
            case .choosing(let choices, let unreadable): choosing(choices, unreadable)
            case .restoring: restoring
            case .done(let restored): done(restored)
            case .stillOn(let restored): stillOn(restored)
            case .turningOn: ProgressView("Turning on the backup…")
            case .backingUp: backingUp
            }
        }
        .padding(24)
        .frame(width: 640)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var connect: some View {
        Group {
            text(
                "Use the Google account that holds the backup. Recall downloads and checks "
                    + "everything before it changes this Mac."
            )
            problem
            ConnectButtons(isConnecting: model.step == .connecting, onClose: onClose) {
                await model.connect()
            }
        }
    }

    private var code: some View {
        Group {
            ConnectedLabel(account: model.account)
            text("Type your recovery code.")
            TextField("Recovery code", text: $model.typed)
                .font(.body.monospaced())
                .autocorrectionDisabled()
                .focused($isTyping)
                .onAppear { isTyping = true }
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

    static func roomForText(onScreen height: CGFloat?) -> CGFloat {
        max(200, (height ?? 800) - 250)
    }

    private func done(_ restored: RestoredHistory) -> some View {
        Group {
            ScrollView { result(restored) }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicatorsFlash(onAppear: true)
                .frame(maxHeight: roomForText)
                .fixedSize(horizontal: false, vertical: true)
            problem
            HStack {
                Spacer()
                if model.isFromDrive {
                    Button("Done", action: onClose).keyboardShortcut(.cancelAction)
                    Button("Back Up This Mac") { Task { await model.backUp() } }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Back Up This Mac") { Task { await model.backUp() } }
                    Button("Done", action: onClose).keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func result(_ restored: RestoredHistory) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            text(RestoreText.result(restored))
            text(RestoreText.recordings(restored, notPlaying: model.notPlaying))
            if let note = RestoreText.withoutWords(restored, model.withoutWords) { text(note) }
            if let note = model.olderArchive { text(note) }
            if model.turnedOffBackup {
                text(
                    "Back Up Everything was still set up from before, and restoring turned it off. "
                        + "If it sent a backup to Google Drive, that copy may still be there. "
                        + "Someone with that Google account and its recovery code could restore it."
                )
            }
            if model.isFromDrive { text(RestoreText.oldMacsBackup) }
            text(RestoreText.backUpToo(isFromDrive: model.isFromDrive))
            text(FullBackupStatus.updateOtherMacs(isRestored: model.isFromDrive))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stillOn(_ restored: RestoredHistory) -> some View {
        Group {
            text(RestoreText.result(restored))
            text(RestoreText.recordings(restored, notPlaying: model.notPlaying))
            if let note = RestoreText.withoutWords(restored, model.withoutWords) { text(note) }
            if let note = model.olderArchive { text(note) }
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

    private var backingUp: some View {
        Group {
            text(RestoreText.backingUp(isFromDrive: model.isFromDrive))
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
}
