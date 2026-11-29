import RecallKit

/// One row of the onboarding window: a permission, why Recall wants it, and
/// where it stands right now.
///
/// This is plain data built from a `PermissionReport`, so tests can check
/// what the window shows without the window or real permissions.
struct OnboardingStep: Identifiable, Equatable {
    let permission: Permission
    let state: PermissionState

    var id: Permission { permission }

    var isDone: Bool { state == .granted }

    var title: String { permission.title }

    /// What Recall does with the permission, in plain words.
    var why: String {
        switch permission {
        case .accessibility:
            "Reads the text on your screen, so you can search what you have seen."
        case .screenRecording:
            "Keeps a visual record of your screen, and records the other side of calls."
        case .microphone:
            "Records your voice in calls, so you can search what was said."
        }
    }

    /// Something the user must know before granting, if anything.
    var note: String? {
        switch permission {
        case .screenRecording:
            "macOS asks you to quit and reopen Recall after you turn this on. Click Quit & Reopen."
        case .accessibility, .microphone:
            nil
        }
    }

    /// The button text. macOS shows its own dialog only the first time, and
    /// only the microphone can say it has not asked yet, so every other
    /// missing permission ends in System Settings.
    var buttonTitle: String {
        switch state {
        case .granted: "Allowed"
        case .notAsked: "Allow…"
        case .denied: "Open System Settings…"
        }
    }

    /// One step per permission, in the order the window shows them.
    static func steps(for report: PermissionReport) -> [OnboardingStep] {
        Permission.allCases.map { OnboardingStep(permission: $0, state: report.state(of: $0)) }
    }
}
