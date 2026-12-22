import AppKit
import Observation
import RecallKit
import RecallStorage
import SwiftUI

@MainActor @Observable
final class FullBackupSetup {
    enum Step: Equatable { case intro, signingIn, code, confirm, turningOn, done }

    private(set) var step = Step.intro
    private(set) var problem: String?
    private(set) var isCopied = false
    var typed = ""

    let code: RecoveryCode
    private let signIn: () async throws -> Void
    private let turnOn: (RecoveryCode) async throws -> Void
    private let copyCode: (String) -> Bool

    init(
        code: RecoveryCode = RecoveryCode(),
        signIn: @escaping () async throws -> Void,
        turnOn: @escaping (RecoveryCode) async throws -> Void,
        copyCode: @escaping (String) -> Bool
    ) {
        self.code = code
        self.signIn = signIn
        self.turnOn = turnOn
        self.copyCode = copyCode
    }

    var isBusy: Bool { step == .signingIn || step == .turningOn }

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

    func copy() { isCopied = copyCode(code.text) }

    func savedCode() {
        guard step == .code else { return }
        problem = nil
        typed = ""
        step = .confirm
    }

    func showCodeAgain() {
        guard step == .confirm else { return }
        problem = nil
        typed = ""
        step = .code
    }

    func confirm() async {
        guard step == .confirm else { return }
        do {
            guard try RecoveryCode(typed: typed) == code else {
                problem = "That’s a different code. Check your saved copy."
                return
            }
        } catch {
            problem = "\(error)"
            return
        }
        problem = nil
        typed = ""
        step = .turningOn
        do {
            try await turnOn(code)
            step = .done
        } catch {
            problem = "The backup is still off. \(FullBackup.plainText(error))"
            step = .confirm
        }
    }
}

struct FullBackupSetupView: View {
    @Bindable var model: FullBackupSetup
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch model.step {
            case .intro, .signingIn: intro
            case .code: code
            case .confirm, .turningOn: confirm
            case .done: done
            }
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var intro: some View {
        Group {
            Text("Back Up Everything").font(.title2).bold()
            text(FullBackupStatus.whatWouldGo)
            text(
                "It’s encrypted before it leaves this Mac. Google can’t read it. To get it back on "
                    + "a new Mac, you need this Google account and a recovery code that Recall "
                    + "shows you next."
            )
            text(
                "Before the first backup, Recall keeps a safety copy of your database on this Mac "
                    + "for 7 days."
            )
            text(FullBackupStatus.offlineGap).foregroundStyle(.secondary)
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
            Text("Save Your Recovery Code").font(.title2).bold()
            text(
                "Keep it somewhere other than this Mac, such as a password manager or on paper. "
                    + "Recall doesn’t keep a copy and can’t show it again. Don’t share your screen "
                    + "while it’s showing."
            )
            Text(verbatim: model.code.text)
                .font(.title3.monospaced())
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Recovery code")
                .accessibilityValue(model.code.text.map(String.init).joined(separator: " "))
            text(
                "Without the code, nobody can open the backup, including you. Anyone with the "
                    + "code and your Google account can."
            )
            HStack {
                Button(model.isCopied ? "Copied" : "Copy") { model.copy() }
                if model.isCopied {
                    Text("The clipboard clears in 90 seconds, or when Recall quits.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
                Button("I Saved It") { model.savedCode() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private var confirm: some View {
        Group {
            Text("Check Your Code").font(.title2).bold()
            text("Type the code from your saved copy. Nothing is sent to Drive until it matches.")
            TextField("Recovery code", text: $model.typed)
                .font(.body.monospaced())
                .autocorrectionDisabled()
                .disabled(model.isBusy)
                .onSubmit { Task { await model.confirm() } }
            problem
            HStack {
                Button("Show Code Again") { model.showCodeAgain() }.disabled(model.isBusy)
                Spacer()
                if model.isBusy { ProgressView().controlSize(.small) }
                Button("Cancel", action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isBusy)
                Button("Turn On Backup") { Task { await model.confirm() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isBusy || model.typed.isEmpty)
            }
        }
    }

    private var done: some View {
        Group {
            Text("Backup Is On").font(.title2).bold()
            text(
                "The first backup starts now and can take a while. Video and audio go separately, "
                    + "and a long history can take hours. You can keep using your Mac."
            )
            text(
                "Before you erase this Mac, pause recording and choose Back Up Now. Wait until "
                    + "Settings → Storage shows a backup from after you paused, and says video and "
                    + "audio that finished before a later time is in this Google account. That can "
                    + "take 20 minutes or more."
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
}
