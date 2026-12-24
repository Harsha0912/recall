import Foundation
import RecallKit

struct OnboardingStep: Identifiable, Equatable {
    let permission: Permission
    let state: PermissionState
    var isPartial = false
    var way: PermissionGuideModel.Way = .list
    var folder = "Applications"
    var screenQuestion = OnboardingAccess.screenQuestion()

    var id: Permission { permission }

    var isDone: Bool { state == .granted }
    var isComplete: Bool { isDone && !isPartial }

    var title: String { permission.title }

    var why: String {
        switch permission {
        case .accessibility:
            "Lets Recall read text on your screen for search."
        case .screenRecording:
            "Lets Recall save screen video and record system audio, including calls."
        case .microphone:
            "Lets Recall record your voice for searchable transcripts."
        }
    }

    var note: String? {
        switch permission {
        case .screenRecording where isDone:
            screenQuestion
        case .screenRecording:
            "Turn on Recall in the first list. If it isn’t there, click + and choose Recall in "
                + "\(folder). If macOS asks, choose Quit & Reopen."
        case .accessibility where isPartial:
            OverrideWords.partial
        case .accessibility where way == .override:
            isDone ? nil : OverrideWords.before
        case .accessibility:
            "Turn on Recall in the list. If it isn’t there, click + and choose Recall in "
                + "\(folder)."
        case .microphone:
            nil
        }
    }

    var movedNote: String? {
        switch permission {
        case .screenRecording where !isDone: "If macOS asks, choose Quit & Reopen."
        case .accessibility where isPartial || way == .override: note
        default: nil
        }
    }

    @MainActor var buttonTitle: String {
        switch state {
        case .granted: isPartial ? "Allow all apps…" : "Granted"
        case .notAsked: "Allow…"
        case .denied:
            PermissionGuide.guided.contains(permission) ? "Allow…" : "Open System Settings…"
        }
    }

    static func steps(
        for report: PermissionReport,
        permissions: [Permission] = Permission.requestable,
        bundle: URL = Bundle.main.bundleURL,
        way: (Permission) -> PermissionGuideModel.Way = { .into($0) }
    ) -> [OnboardingStep] {
        let folder =
            PermissionGuideModel.isTemporary(bundle)
            ? "Applications" : PermissionGuideModel.folder(of: bundle)
        return permissions.map {
            OnboardingStep(
                permission: $0,
                state: report.state(of: $0),
                isPartial: report.isPartial($0),
                way: way($0),
                folder: folder
            )
        }
    }
}
