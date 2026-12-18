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
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    privacySummary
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
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()

            HStack {
                Text(
                    model.startError
                        ?? "On first launch, Skip for now leaves Recall paused. Choose Resume Recording in the menu to start."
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
        .frame(width: 560, height: Self.height(visible: NSScreen.main?.visibleFrame.height ?? 720))
    }

    static func height(visible: CGFloat) -> CGFloat {
        min(680, max(320, visible - 60))
    }

    private var startAtLogin: Binding<Bool> {
        Binding(get: { model.startsAtLogin }, set: { model.setStartsAtLogin($0) })
    }

    private func connectClaude(_ claudeCommand: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Connect to Claude Code (optional)").font(.headline)
                Text(
                    "Lets Claude Code ask Recall about your recent work. "
                        + "Claude sees only the answers to what it asks."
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
                            ? "Added to Claude Code. Ask in a new session: "
                                + "\"What have I been working on?\""
                            : "Then ask in a new Claude Code session: "
                                + "\"What have I been working on?\""
                    )
                    .foregroundStyle(.secondary)
                    Text("Choose Allow when Claude asks to use Recall.")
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
                "History is encrypted locally. Connected AI apps, Drive and exports can share data. "
                    + "Video can contain visible secrets. Close private windows before starting."
            )
            Text("Use Pause Recording or Delete Recent in the Recall menu.")
            Text(
                "See Uninstall in the README to remove local history and keys. "
                    + "Backups and exports may remain."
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
    let canReadText: Bool
    let shortcut: String?
    let latestSeen: @MainActor () async -> String?
    let onSearch: () -> Void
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
                seen.map { "Recent screen text from \($0)" }
                    ?? (canReadText
                        ? "Switch to another app for a moment, then come back here."
                        : "Allow Accessibility for searchable screen text."),
                systemImage: canReadText ? "eye" : "eye.slash"
            )
            .foregroundStyle(.tint)
            .lineLimit(1)
            if let shortcut {
                Text("Press \(shortcut) in any app to search.").font(.headline)
            }
            Text("Pause or delete recent history any time from the Recall menu.")
                .foregroundStyle(.secondary)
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
            guard canReadText else { return }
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
