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
                "Recall needs up to three macOS permissions. Each one turns on one part of it. "
                    + "If System Settings opens, switch Recall on in the list."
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
                    "On the first launch, Skip for now leaves Recall paused until you choose "
                        + "Resume Recording in the menu. "
                        + "A missing permission only turns off that part."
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
                    "Search works without Claude Code. If connected, Claude Code can send "
                        + "Recall results to its model provider."
                )
                if connected == false {
                    Text(
                        "Recall could not run Claude Code from here. The command is copied: "
                            + "paste it into Terminal and press Return:"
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
                "Everything stays on this Mac, encrypted with a key in your Keychain. "
                    + "Nothing is sent anywhere unless you connect Claude."
            )
            Text("Choose Pause Recording in the Recall menu to pause at any time.")
            Text("Choose Delete Recent in the Recall menu to remove recent history.")
            Text(
                "To delete everything, choose Settings → Storage → Open Data Folder, "
                    + "quit Recall, then move that folder to the Trash."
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
    let onSearch: () -> Void
    let onDone: () -> Void
    @State private var seen: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Recall is recording", systemImage: "record.circle")
                .font(.title2).bold()
            Text(
                "Work as usual. In a minute, search for something you just saw or said, "
                    + "and Recall finds the moment."
            )
            .fixedSize(horizontal: false, vertical: true)
            Label(
                seen.map { "Recall just saw \($0)" }
                    ?? "Switch to another app for a moment, then come back here.",
                systemImage: "eye"
            )
            .foregroundStyle(.tint)
            .lineLimit(1)
            if let shortcut {
                Text("Press \(shortcut) in any app to search.").font(.headline)
            }
            Text(
                "Search works without AI. Check the app and time beside a match. "
                    + "Pause or delete recent history from the Recall menu."
            )
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.cancelAction)
                Button("Open search", action: onSearch)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .task {
            while !Task.isCancelled {
                if let latest = await latestSeen() {
                    seen = latest
                }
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
