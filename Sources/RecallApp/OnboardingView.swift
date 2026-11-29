import RecallKit
import SwiftUI

/// The onboarding window's content: one row per permission, what stays
/// private, and the two ways out.
struct OnboardingView: View {
    let model: OnboardingModel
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

    private var privacySummary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Your privacy").font(.headline)
            Text(
                "Everything stays on this Mac, encrypted with a key in your Keychain. Nothing is sent anywhere."
            )
            Text("Pause any time: run `recall pause` in Terminal, or use the menu.")
            Text("Delete recent history: `recall delete --last 15m --yes`.")
            Text("Delete everything: run `scripts/uninstall.sh --delete-data`.")
        }
        .font(.callout)
        // Wrap long lines instead of cutting them off with "…".
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// One permission: a status dot that turns green, the reason, and a button.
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
