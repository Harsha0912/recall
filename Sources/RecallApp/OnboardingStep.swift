import Foundation
import RecallKit

struct OnboardingStep: Identifiable, Equatable {
    let permission: Permission
    let state: PermissionState
    var folder = "Applications"

    var id: Permission { permission }

    var isDone: Bool { state == .granted }

    var title: String { permission.title }

    var why: String {
        switch permission {
        case .accessibility:
            "Lets Recall read text on your screen for search."
        case .screenRecording:
            "Lets Recall save screen video. Sound from your Mac, such as other people on a call, "
                + "is off until you turn it on in Settings → Calls & Sound."
        case .microphone:
            "Lets Recall save speech the microphone hears, yours and other people’s, so you can "
                + "search it."
        }
    }

    var note: String? {
        switch permission {
        case .screenRecording where isDone:
            nil
        case .screenRecording:
            "Turn on Recall in the first list. If it isn’t there, click + and choose Recall in "
                + "\(folder). macOS may ask for your password. If it offers Quit & Reopen, choose it."
        case .accessibility:
            "Turn on Recall in the list. If it isn’t there, click + and choose Recall in "
                + "\(folder). macOS may ask for your password."
        case .microphone:
            nil
        }
    }

    var movedNote: String? {
        permission == .screenRecording && !isDone ? "If macOS asks, choose Quit & Reopen." : nil
    }

    @MainActor var buttonTitle: String {
        switch state {
        case .granted: "Granted"
        case .notAsked: "Allow…"
        case .denied:
            PermissionGuide.guided.contains(permission) ? "Allow…" : "Open System Settings…"
        }
    }

    static func steps(
        for report: PermissionReport,
        permissions: [Permission] = Permission.requestable,
        bundle: URL = Bundle.main.bundleURL
    ) -> [OnboardingStep] {
        let folder =
            PermissionGuideModel.isTemporary(bundle)
            ? "Applications" : PermissionGuideModel.folder(of: bundle)
        return permissions.map {
            OnboardingStep(permission: $0, state: report.state(of: $0), folder: folder)
        }
    }
}
