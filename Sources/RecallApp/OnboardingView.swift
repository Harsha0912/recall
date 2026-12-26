import RecallKit
import SwiftUI

struct OnboardingView: View {
    let model: OnboardingModel
    let claudeCommand: String?
    var onRestore: (() -> Void)?
    let runConnect: @Sendable (ClaudeEntry?) async -> ClaudeConnection
    let onSkip: () -> Void
    let onFinish: () -> Void
    var screenQuestion = OnboardingAccess.screenQuestion()

    @State private var connection: ClaudeConnection?
    @State private var connecting = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var contentHeight: CGFloat = 0
    @State private var scrollHeight: CGFloat = 0

    var body: some View {
        if model.hasMoved { moved } else { welcome }
    }

    private var moved: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Allow access once more").font(.title2).bold()
            Text(
                "This Recall is signed in a new way, so macOS needs you to allow it again. "
                    + "You do this once. Your history and settings are still here."
            )
            .foregroundStyle(.secondary)
            if let limit = model.movedLimit {
                Text(limit).font(.callout).bold().foregroundStyle(warning)
            }
            ForEach(model.steps) { step in
                OnboardingStepRow(
                    step: step,
                    note: step.movedNote,
                    isNext: step.permission == model.stillWanted.first
                ) {
                    Task { await model.allow(step.permission) }
                }
            }
            HStack {
                Spacer()
                Button(model.stillWanted.isEmpty ? "Done" : "Later", action: onSkip)
                    .keyboardShortcut(model.stillWanted.isEmpty ? .defaultAction : .cancelAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var canRecordScreen: Bool {
        model.steps.contains { $0.permission == .screenRecording && $0.isDone }
    }

    private var warning: Color {
        colorScheme == .dark ? .orange : Color(red: 0.7, green: 0.32, blue: 0)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                RecallLogo()
                Text(model.isReturning ? "Recall is open again" : "Welcome to Recall")
                    .font(.title2).bold()
            }
            if let summary = model.returnSummary {
                Text(summary).fixedSize(horizontal: false, vertical: true)
            }
            if let note = model.pauseNote {
                Label(note, systemImage: "pause.circle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(
                        "Choose what to record. For searchable screen text, allow Accessibility. "
                            + "You can use local search without an AI app."
                    )
                    .foregroundStyle(.secondary)

                    if let onRestore, model.offersRestore { restoreOffer(onRestore) }

                    ForEach(model.steps) { step in
                        OnboardingStepRow(step: step, note: step.note) {
                            Task { await model.allow(step.permission) }
                        }
                    }

                    if model.menuBarIconHidden {
                        Text(MenuBarHint.welcomeLine)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                .yellow.opacity(0.18),
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                    }

                    if let claudeCommand { connectClaude(claudeCommand) }

                    Toggle("Start Recall when I log in", isOn: startAtLogin)
                    if let message = model.loginItemMessage {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }

                    privacySummary
                }
                .frame(width: 512, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    contentHeight = $0
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                scrollHeight = $0
            }
            .padding(.trailing, -24)
            .overlay(alignment: .bottom) {
                if contentHeight > scrollHeight + 1 { Divider() }
            }

            if let error = model.startError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let screenQuestion, canRecordScreen {
                Text(screenQuestion)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.keepsRecording {
                HStack {
                    Spacer()
                    Button("Done", action: onSkip)
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                choices
            }
        }
        .padding(24)
        .frame(width: 560)
        .frame(maxHeight: model.maxHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func restoreOffer(_ onRestore: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Moving from another Mac?").font(.headline)
                Text(
                    "Use your Google Drive backup and its recovery code to get your history back. Do "
                        + "it before you start recording, skip or close this window: after that, "
                        + "Recall starts a new history and can’t restore here. Need to find your code "
                        + "first? Leave this window open, or choose Quit in the Recall menu. The offer "
                        + "is still here when you reopen Recall."
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Restore from Google Drive…", action: onRestore)
        }
    }

    private var choices: some View {
        HStack {
            Text(
                "Skip for now leaves recording as it is. If paused, choose "
                    + "Resume Recording in the Recall menu when you’re ready."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Skip for now", action: onSkip)
            Button("Start recording", action: onFinish)
                .buttonStyle(.borderedProminent)
                .tint(RecallPalette.button)
                .disabled(model.hasJustChanged)
        }
    }

    private var startAtLogin: Binding<Bool> {
        Binding(get: { model.startsAtLogin }, set: { model.setStartsAtLogin($0) })
    }

    private func connectClaude(_ claudeCommand: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Connect to Claude Code (optional)").font(.headline)
                Text(
                    "If you already have a different Recall entry, Connect asks before "
                        + "replacing it. Claude Code can send results to its model provider."
                )
                if let connection {
                    Text(connection.welcomeNote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if case .different(let entry) = connection {
                    Button("Replace Entry") { connect(replacing: entry) }
                        .disabled(connecting)
                        .padding(.vertical, 6)
                }
                if case .failed = connection {
                    Text(claudeCommand)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    Text("If the command succeeds, start a new Claude Code session.")
                        .foregroundStyle(.secondary)
                }
                if connected {
                    Text("After setup, go to \(FirstSearchCheck.location).")
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(connected ? "Added" : "Connect") { connect(replacing: nil) }
                .disabled(connecting || connected || lost)
        }
    }

    private var connected: Bool { connection?.isConnected == true }

    private var lost: Bool {
        if case .lost = connection { return true }
        return false
    }

    private func connect(replacing reviewed: ClaudeEntry?) {
        connecting = true
        Task {
            connection = await runConnect(reviewed)
            connecting = false
        }
    }

    private var privacySummary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Your privacy").font(.headline)
            Text(
                "Recall encrypts your history on this Mac with keys in Keychain. "
                    + "Backups you set up separately can store copies elsewhere. "
                    + "Compatible AI apps you connect can search your history and send "
                    + "results to their providers."
            )
            Text("Use Pause Recording or Delete Recent in the Recall menu.")
            Text(
                "To remove local history, choose Settings → Storage → Open Data Folder. "
                    + "Close connected apps and stop other Recall commands. Choose Quit & Close "
                    + "AI Connections. Once Recall quits, move the folder to the Trash. "
                    + "Other copies may remain."
            )
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct OnboardingDoneView: View {
    let shortcut: @MainActor () -> String?
    let latestSeen: @MainActor () async -> String?
    let access: @MainActor () -> OnboardingAccess
    let onAction: (MenuAction) -> Void
    let onDone: () -> Void
    var screenQuestion = OnboardingAccess.screenQuestion()
    @State private var seen: String?
    @State private var currentShortcut: String?
    @State private var current: OnboardingAccess?

    private var allowed: OnboardingAccess { current ?? access() }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(
                allowed.none ? "Recall can’t record yet" : "Recording requested",
                systemImage: allowed.none ? "exclamationmark.triangle" : "record.circle"
            )
            .font(.title2).bold()
            .accessibilityAddTraits(.isHeader)
            Text(
                allowed.none
                    ? "Recall needs at least one of these to start."
                    : "Check the Recall menu to see which sources are recording. "
                        + "Permissions and exclusions can limit what gets saved."
            )
            .fixedSize(horizontal: false, vertical: true)
            if !allowed.missing.isEmpty || allowed.isPartial {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        if allowed.isPartial {
                            Text(OverrideWords.some).font(.headline)
                            Text(OverrideWords.partial)
                        }
                        if !allowed.missing.isEmpty { Text("Access needed").font(.headline) }
                        ForEach(allowed.missing, id: \.self) { permission in
                            Text(OnboardingAccess.line(for: permission))
                        }
                        if allowed.missing.contains(.screenRecording) {
                            Text(OnboardingAccess.reopenNote)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            if let screenQuestion {
                                Text(screenQuestion)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Review Permissions…") { onAction(.settings(.permissions)) }
                        .keyboardShortcut(allowed.none ? .defaultAction : nil)
                }
            }
            if !allowed.missing.contains(.accessibility) {
                Label(
                    seen.map { "Recently saved from \($0)" }
                        ?? "For screen text, check Settings → Status.",
                    systemImage: "eye"
                )
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Text(
                "Search saved history on this Mac without AI. "
                    + "If you connect an AI app, compare its answer with a local result."
            )
            .fixedSize(horizontal: false, vertical: true)
            if let shortcut = currentShortcut ?? shortcut() {
                Text("Press \(shortcut) in any app to search.")
            }
            Text("Pause or delete recent history any time from the Recall menu.")
                .foregroundStyle(.secondary)
            HStack {
                Button(FirstSearchCheck.title) { onAction(.settings(.aiApps)) }
                    .help(FirstSearchCheck.location)
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.cancelAction)
                Button("Open search") { onAction(.openSearchPage) }
                    .keyboardShortcut(allowed.none ? nil : .defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .task {
            while !Task.isCancelled {
                current = access()
                currentShortcut = shortcut()
                seen = await latestSeen()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

struct OnboardingAccess: Equatable {
    var missing: [Permission]
    var none: Bool
    var isPartial = false

    init(report: PermissionReport, permissions: [Permission] = Permission.requestable) {
        missing = permissions.filter { report.state(of: $0) != .granted }
        none = !permissions.isEmpty && missing.count == permissions.count
        isPartial = permissions.contains(where: report.isPartial)
    }

    static let reopenNote =
        "Already allowed screen recording? Quit Recall and open it again."

    static func screenQuestion(
        on version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> String? {
        guard version.majorVersion >= 15 else { return nil }
        return "macOS may ask if Recall can “bypass the system private window picker”. "
            + "The question comes from macOS. Choose Allow, or Recall can’t record your screen."
    }

    static func line(for permission: Permission) -> String {
        switch permission {
        case .accessibility: "Accessibility, for searchable screen text"
        case .screenRecording:
            "Screen & System Audio Recording, for screen video and optional call sound"
        case .microphone: "Microphone, for speech it hears"
        }
    }
}

struct OnboardingStepRow: View {
    let step: OnboardingStep
    let note: String?
    var isNext = false
    let onAllow: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: step.isComplete ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(step.isComplete ? .green : .secondary)
                .font(.title2)
                .accessibilityLabel(step.isPartial ? OverrideWords.some : "Not granted")
                .accessibilityHidden(step.isComplete)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).font(.headline)
                Text(step.why)
                if let note {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if step.isComplete {
                Text(step.buttonTitle)
                    .accessibilityLabel("\(step.title): \(step.buttonTitle)")
            } else if isNext {
                allow.buttonStyle(.borderedProminent).tint(RecallPalette.button)
            } else {
                allow
            }
        }
    }

    private var allow: some View {
        Button(step.buttonTitle, action: onAllow)
            .accessibilityLabel("\(step.title): \(step.buttonTitle)")
    }
}
