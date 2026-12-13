import RecallKit

struct OnboardingStep: Identifiable, Equatable {
    let permission: Permission
    let state: PermissionState

    var id: Permission { permission }

    var isDone: Bool { state == .granted }

    var title: String { permission.title }

    var why: String {
        switch permission {
        case .accessibility:
            "Reads the text on your screen, so you can search what you have seen."
        case .screenRecording:
            "Keeps a visual record of your screen, and records the other side of calls."
        case .microphone:
            "Records your voice whenever Recall is not paused, so you can search what was said."
        }
    }

    var note: String? {
        switch permission {
        case .screenRecording:
            "macOS asks you to quit and reopen Recall after you turn this on. Click Quit & Reopen."
        case .accessibility, .microphone:
            nil
        }
    }

    var buttonTitle: String {
        switch state {
        case .granted: "Allowed"
        case .notAsked: "Allow…"
        case .denied: "Open System Settings…"
        }
    }

    static func steps(
        for report: PermissionReport,
        permissions: [Permission] = Permission.requestable
    ) -> [OnboardingStep] {
        permissions.map { OnboardingStep(permission: $0, state: report.state(of: $0)) }
    }
}
