import Foundation
import Observation
import RecallKit

@MainActor
@Observable
final class PermissionGuideModel {
    enum Stage: Equatable {
        case drag, dragging, dropped, steps, moveFirst, removeFirst, reopen, openFromFinder
    }

    let permission: Permission
    let name: String
    let bundle: URL
    var side = PermissionGuidePlacement.Side.below
    var hasTriedClearing = false
    private(set) var stage: Stage
    private var start = Stage.drag

    init(permission: Permission, bundle: URL, name: String, isTemporary: Bool) {
        self.permission = permission
        self.bundle = bundle
        self.name = name
        stage = isTemporary ? .moveFirst : .drag
    }

    var stages: [Stage] {
        stage == .moveFirst
            ? [.moveFirst]
            : [.drag, .dragging, .dropped, .steps, .removeFirst, .reopen, .openFromFinder]
    }

    func sample(at stage: Stage) -> PermissionGuideModel {
        let sample = PermissionGuideModel(
            permission: permission,
            bundle: bundle,
            name: name,
            isTemporary: stage == .moveFirst
        )
        sample.stage = stage
        return sample
    }

    var showsTile: Bool {
        switch stage {
        case .drag, .dragging, .dropped, .removeFirst: true
        case .steps, .moveFirst, .reopen, .openFromFinder: false
        }
    }
    var showsArrow: Bool { stage == .drag }

    func dragBegan() {
        guard showsTile else { return }
        stage = .dragging
    }

    func dragEnded(accepted: Bool, overSettings: Bool) {
        guard stage == .dragging else { return }
        guard overSettings else {
            stage = start
            return
        }
        stage = accepted ? .dropped : .steps
    }

    func showSteps() {
        guard stage != .moveFirst else { return }
        stage = .steps
    }

    func showDrag() {
        guard stage != .moveFirst else { return }
        stage = start
    }

    func askToRemove() {
        guard stage == .drag else { return }
        start = .removeFirst
        stage = start
    }

    func askToReopen() {
        guard stage == .drag else { return }
        stage = .reopen
    }

    func askToOpenFromFinder() {
        guard stage == .drag else { return }
        stage = .openFromFinder
    }

    var title: String {
        switch stage {
        case .drag, .dragging: "Drag \(name) into the list \(direction)"
        case .dropped: "Check that \(name)’s switch is on"
        case .steps: "Add \(name) with the + button"
        case .moveFirst: "Move \(name) to Applications first"
        case .removeFirst: "Remove the old \(name) first"
        case .reopen: "Quit and reopen \(name)"
        case .openFromFinder: "Open \(name) from Finder"
        }
    }

    var detail: String {
        switch stage {
        case .drag, .dragging:
            permission == .screenRecording
                ? "This is for \(permission.title). If you see two lists, use the first one. "
                    + "Already there? Turn on its switch, then quit and reopen \(name)."
                : "This is for \(permission.title). Already there? Turn on its switch."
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
        case .openFromFinder:
            "Another copy is open, or a different app started this one. Quit every \(name), open "
                + "it from Finder, then choose Allow again."
        }
    }

    private var stuck: String {
        let add = "select \(name) in the list, click −, then add it again."
        return permission == .screenRecording
            ? "If it’s on, quit \(name) and open it again. If that doesn’t help, \(add)"
            : "If it’s on but \(name) still needs access, \(add)"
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

    private var folder: String { Self.folder(of: bundle) }

    nonisolated static func folder(of bundle: URL) -> String {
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

    nonisolated static func isTemporary(
        _ bundle: URL,
        isReadOnly: (URL) -> Bool = {
            (try? $0.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
        }
    ) -> Bool {
        bundle.path.contains("/AppTranslocation/") || isReadOnly(bundle)
    }
}
