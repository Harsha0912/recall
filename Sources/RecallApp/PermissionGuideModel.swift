import Foundation
import Observation
import RecallKit

@MainActor
@Observable
final class PermissionGuideModel {
    enum Stage: Equatable {
        case drag, dragging, dropped, steps, moveFirst, removeFirst, reopen
    }

    let permission: Permission
    let name: String
    let bundle: URL
    var side = PermissionGuidePlacement.Side.below
    private(set) var stage: Stage

    init(permission: Permission, bundle: URL, name: String, isTemporary: Bool) {
        self.permission = permission
        self.bundle = bundle
        self.name = name
        stage = isTemporary ? .moveFirst : .drag
    }

    var showsTile: Bool {
        switch stage {
        case .drag, .dragging, .dropped, .removeFirst: true
        case .steps, .moveFirst, .reopen: false
        }
    }
    var showsArrow: Bool { stage == .drag }

    func dragBegan() {
        guard showsTile else { return }
        stage = .dragging
    }

    func dragEnded(accepted: Bool, overSettings: Bool) {
        guard stage == .dragging else { return }
        stage = accepted ? .dropped : overSettings ? .steps : .drag
    }

    func showSteps() {
        guard stage != .moveFirst else { return }
        stage = .steps
    }

    func showDrag() {
        guard stage != .moveFirst else { return }
        stage = .drag
    }

    func askToRemove() {
        guard stage == .drag else { return }
        stage = .removeFirst
    }

    func askToReopen() {
        guard stage == .drag else { return }
        stage = .reopen
    }

    var title: String {
        switch stage {
        case .drag, .dragging: "Drag \(name) into the list \(direction)"
        case .dropped: "Check that \(name)’s switch is on"
        case .steps: "Add \(name) with the + button"
        case .moveFirst: "Move \(name) to Applications first"
        case .removeFirst: "Remove the old \(name) first"
        case .reopen: "Quit and reopen \(name)"
        }
    }

    var detail: String {
        switch stage {
        case .drag, .dragging:
            permission == .screenRecording
                ? "If you see two lists, use the first one. Already there? Turn on its switch."
                : "Already there? Turn on its switch."
        case .dropped:
            "macOS may ask for your password first. \(stuck)"
        case .steps:
            "Already in the list? Turn on its switch. \(stuck)"
        case .moveFirst:
            "This is a temporary copy. Quit it, drag \(name) into Applications and open it "
                + "from there. Then allow access."
        case .removeFirst:
            "If \(name) is already in the list, select it and click −. Its switch can be on and "
                + "still belong to your old copy. Then drag this \(name) into the list."
        case .reopen:
            "macOS already allows this. \(name) can use it after you quit and reopen it."
        }
    }

    private var stuck: String {
        "If it’s on but \(name) still needs access, select \(name) in the list, click −, "
            + "then add it again."
    }

    var stepsButton: String { stage == .dropped ? "Not in the list?" : "Can’t drag it?" }

    var steps: [String] {
        [
            permission == .screenRecording
                ? "Click + under the first list." : "Click + under the list.",
            "Open \(folder), choose \(name) and click Open.",
            "Turn on the switch next to \(name).",
        ]
    }

    private var folder: String {
        let parent = bundle.deletingLastPathComponent()
        return parent.path == "/Applications"
            ? "Applications" : (parent.path as NSString).abbreviatingWithTildeInPath
    }

    private var direction: String {
        switch side {
        case .below: "above"
        case .above: "below"
        case .right: "on the left"
        case .left, .overSidebar: "on the right"
        }
    }

    static func isTemporary(
        _ bundle: URL,
        isReadOnly: (URL) -> Bool = {
            (try? $0.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
        }
    ) -> Bool {
        bundle.path.contains("/AppTranslocation/") || isReadOnly(bundle)
    }
}
