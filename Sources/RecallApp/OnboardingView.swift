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
        VStack(alignment: .leading, spacing: PanelMetrics.edge) {
            VStack(alignment: .leading, spacing: PanelMetrics.tight) {
                Text("Welcome to Recall").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("Choose what to record. Local search works without an AI app.")
                    .foregroundStyle(.secondary)
            }

            OnboardingCard {
                ForEach(Array(model.steps.enumerated()), id: \.element.id) { index, step in
                    if index > 0 { Divider() }
                    OnboardingStepRow(step: step) {
                        Task { await model.allow(step.permission) }
                    }
                }
            }

            if model.menuBarIconHidden {
                Text(MenuBarHint.welcomeLine)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(PanelMetrics.gap)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        .yellow.opacity(0.18),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
            }

            OnboardingCard {
                Toggle(isOn: startAtLogin) {
                    Text("Start Recall when I log in")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                if let message = model.loginItemMessage { SettingsNote(message) }
                if let claudeCommand {
                    Divider()
                    connectClaude(claudeCommand)
                }
            }

            privacySummary

            HStack(spacing: PanelMetrics.gap) {
                SettingsNote(
                    "Skipping leaves recording as it is. If it’s paused, choose Resume Recording in the Recall menu when you’re ready."
                )
                Button("Skip for Now", action: onSkip).fixedSize()
                Button("Start Recording", action: onFinish)
                    .buttonStyle(.borderedProminent)
                    .fixedSize()
            }
        }
        .padding(PanelMetrics.edge)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var startAtLogin: Binding<Bool> {
        Binding(get: { model.startsAtLogin }, set: { model.setStartsAtLogin($0) })
    }

    private func connectClaude(_ claudeCommand: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Connect to Claude Code (optional)")
                Text(
                    "Claude Code can send results to its model provider. Connecting replaces your user-level Recall entry, so skip this if you already have one."
                )
                if connected == false {
                    Text(
                        "Setup couldn’t finish. For a new entry only, select the command "
                            + "below, then Control-click and choose Copy for Terminal."
                    )
                    .foregroundStyle(.secondary)
                    Text(claudeCommand)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                if let connected {
                    Text(
                        connected
                            ? "Added to Claude Code. Start a new session. No answer checked yet."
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
                    connected = await runConnect()
                    connecting = false
                }
            }
            .disabled(connecting || connected == true)
        }
    }

    private var privacySummary: some View {
        VStack(alignment: .leading, spacing: PanelMetrics.tight) {
            Label("Your privacy", systemImage: "lock.fill").font(.headline)
            Text(
                "Your history is encrypted on this Mac, with keys in Keychain. AI apps you "
                    + "connect can search it and send results to their providers. Backups you "
                    + "set up separately can store copies elsewhere."
            )
            Text(
                "Pause or delete recent history from the Recall menu. To remove all of it, "
                    + "choose Settings → Storage → Open Data Folder. Close connected apps and "
                    + "stop other Recall commands. Choose Quit & Close AI Connections. Once "
                    + "Recall quits, move the folder to the Trash. Other copies may remain."
            )
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, PanelMetrics.gap)
    }
}

struct OnboardingCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(PanelMetrics.gap)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                .quaternary.opacity(0.5),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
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
        .padding(PanelMetrics.edge)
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
                Text(step.title)
                SettingsNote(
                    [step.why, step.note].compactMap { $0 }.joined(
                        separator: " "
                    )
                )
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if step.isDone {
                Text(step.buttonTitle).accessibilityHidden(true)
            } else {
                Button(step.buttonTitle, action: onAllow)
                    .accessibilityLabel("\(step.title): \(step.buttonTitle)")
            }
        }
    }
}
