import RecallKit
import SwiftUI

struct OnboardingView: View {
    let model: OnboardingModel
    let onConnectClaude: () -> Void
    let onSkip: () -> Void
    let onFinish: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Welcome to Recall").font(.title2).bold()
            Text("Recall needs up to three macOS permissions. Each one turns on one part of it.")
                .foregroundStyle(.secondary)

            ForEach(model.steps) { step in
                OnboardingStepRow(step: step) {
                    Task { await model.allow(step.permission) }
                }
            }

            connectClaude

            Toggle("Start Recall when I log in", isOn: startAtLogin)
            if let message = model.loginItemMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }

            privacySummary

            HStack {
                Text(
                    "A missing permission only turns off that part. Change it any time from the menu."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                Spacer()
                Button("Skip for now", action: onSkip)
                Button("Start recording", action: onFinish)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
    }

    private var startAtLogin: Binding<Bool> {
        Binding(get: { model.startsAtLogin }, set: { model.setStartsAtLogin($0) })
    }

    private var connectClaude: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Connect to Claude (optional)").font(.headline)
                Text(
                    "Lets Claude ask Recall about your recent work. "
                        + "Claude sees only the answers to what it asks."
                )
            }
            Spacer()
            Button("Connect to Claude…", action: onConnectClaude)
        }
    }

    private var privacySummary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Your privacy").font(.headline)
            Text(
                "Everything stays on this Mac, encrypted with a key in your Keychain. Nothing is sent anywhere."
            )
            Text("Pause any time: choose Pause recording in the Recall menu.")
            Text("Delete recent history: choose Delete last 15 minutes in the Recall menu.")
            Text("Delete everything: run `scripts/uninstall.sh --delete-data`.")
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
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).font(.headline)
                Text(step.why)
                if let note = step.note {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(step.buttonTitle, action: onAllow)
                .disabled(step.isDone)
        }
    }
}
