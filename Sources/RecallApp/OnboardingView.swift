import AppKit
import RecallKit
import SwiftUI

struct OnboardingView: View {
    let model: OnboardingModel
    let claudeCommand: String?
    let runConnect: @Sendable () async -> Bool
    let onSkip: () -> Void
    let onFinish: () -> Void

    @State private var connected: Bool?
    @State private var connecting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Welcome to Recall").font(.title2).bold()
            Text(
                "Choose what to record. For searchable screen text, allow Accessibility. "
                    + "You can use local search without an AI app."
            )
            .foregroundStyle(.secondary)

            ForEach(model.steps) { step in
                OnboardingStepRow(step: step) {
                    Task { await model.allow(step.permission) }
                }
            }

            if model.menuBarIconHidden {
                Text(MenuBarHint.welcomeLine)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.yellow.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
            }

            if let claudeCommand { connectClaude(claudeCommand) }

            Toggle("Start Recall when I log in", isOn: startAtLogin)
            if let message = model.loginItemMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }

            privacySummary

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
            }
        }
        .padding(24)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var startAtLogin: Binding<Bool> {
        Binding(get: { model.startsAtLogin }, set: { model.setStartsAtLogin($0) })
    }

    private func connectClaude(_ claudeCommand: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Connect to Claude Code (optional)").font(.headline)
                Text(
                    "Connect replaces your user-level Recall entry. Skip this if you already "
                        + "have one. Claude Code can send results to its model provider."
                )
                if connected == false {
                    Text(
                        "Setup couldn’t finish. Check for an existing Recall entry before "
                            + "running this command in Terminal."
                    )
                    .foregroundStyle(.secondary)
                    Text(claudeCommand)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                if let connected {
                    Text(
                        connected
                            ? "Added to Claude Code. No answer checked yet."
                            : "If the command succeeds, start a new Claude Code session."
                    )
                    .foregroundStyle(.secondary)
                    Text("After setup, go to \(FirstSearchCheck.location).")
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(connected == true ? "Added" : "Connect") {
                connecting = true
                Task {
                    let worked = await runConnect()
                    if !worked {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(claudeCommand, forType: .string)
                    }
                    connected = worked
                    connecting = false
                }
            }
            .disabled(connecting || connected == true)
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
                "To remove local history, choose Settings → Storage → Open Data Folder, "
                    + "quit Recall, then move that folder to the Trash. Other copies may remain."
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
    let shortcut: String?
    let latestSeen: @MainActor () async -> String?
    let onAction: (MenuAction) -> Void
    let onDone: () -> Void
    @State private var seen: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Recording requested", systemImage: "record.circle")
                .font(.title2).bold()
            Text(
                "Check the Recall menu to see which sources are recording. "
                    + "Permissions and exclusions can limit what gets saved."
            )
            .fixedSize(horizontal: false, vertical: true)
            Label(
                seen.map { "Recently saved from \($0)" }
                    ?? "For screen text, check Settings → Diagnostics.",
                systemImage: "eye"
            )
            .foregroundStyle(.secondary)
            .lineLimit(1)
            Text(
                "Search saved history on this Mac without AI. "
                    + "If you connect an AI app, compare its answer with a local result."
            )
            .fixedSize(horizontal: false, vertical: true)
            if let shortcut {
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
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .task {
            while !Task.isCancelled {
                seen = await latestSeen()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

struct OnboardingStepRow: View {
    let step: OnboardingStep
    let onAllow: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: step.isDone ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(step.isDone ? .green : .secondary)
                .font(.title2)
                .accessibilityLabel(step.isDone ? "Allowed" : "Not allowed yet")
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).font(.headline)
                Text(step.why)
                if let note = step.note {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(step.buttonTitle, action: onAllow)
                .disabled(step.isDone)
                .accessibilityLabel("\(step.title): \(step.buttonTitle)")
        }
    }
}
