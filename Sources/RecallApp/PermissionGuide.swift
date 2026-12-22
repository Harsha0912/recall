import AppKit
import RecallKit
import SwiftUI

@MainActor
final class PermissionGuide {
    static let shared = PermissionGuide()
    static let guided: Set<Permission> = [.accessibility, .screenRecording]
    static let patience: TimeInterval = 300

    var openSettings: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var isGranted: (Permission) -> Bool = { Permissions.current().state(of: $0) == .granted }
    var desktop: () -> PermissionGuideDesktop = { PermissionGuideDesktop.current() }
    var screens: () -> [CGRect] = { NSScreen.screens.map(\.visibleFrame) }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var bundle = Bundle.main.bundleURL
    var isTemporary: (URL) -> Bool = { PermissionGuideModel.isTemporary($0) }
    var clearOldEntry: @Sendable (Permission) -> PermissionEntry.Outcome = {
        PermissionEntry.live.clear($0)
    }
    var schedules = true

    private(set) var model: PermissionGuideModel?
    private(set) var panel: PermissionGuidePanel?
    private(set) var placement: PermissionGuidePlacement?
    private var clearing: Permission?
    private var timer: Timer?
    private var lastSettings: CGRect?
    private var lastSeen: TimeInterval = 0
    private var lastMoved: TimeInterval = -.infinity
    private var lastChecked: TimeInterval = -.infinity
    private var hasSeenSettings = false
    private var heights: [CGFloat: CGFloat] = [:]
    private var measured: PermissionGuideModel.Stage?

    var isOpen: Bool { model != nil }

    func open(_ permission: Permission) {
        guard let url = permission.settingsURL else { return }
        openSettings(url)
        guard Self.guided.contains(permission), !isGranted(permission) else { return close() }
        if model?.permission == permission { return }
        close()
        let name = FileManager.default.displayName(atPath: bundle.path)
        model = PermissionGuideModel(
            permission: permission,
            bundle: bundle,
            name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name,
            isTemporary: isTemporary(bundle)
        )
        hasSeenSettings = false
        lastSeen = now()
        lastMoved = -.infinity
        lastChecked = -.infinity
        schedule(after: 0.1)
    }

    func begin(_ permission: Permission) async {
        guard Self.guided.contains(permission), !isGranted(permission), !isTemporary(bundle),
            model?.permission != permission
        else { return open(permission) }
        guard clearing == nil else { return }
        clearing = permission
        let clear = clearOldEntry
        let outcome = await Task.detached { clear(permission) }.value
        clearing = nil
        open(permission)
        switch outcome {
        case .cleared: break
        case .alreadyAllowed: model?.askToReopen()
        case .failed: model?.askToRemove()
        }
    }

    func close() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        placement = nil
        lastSettings = nil
        heights = [:]
        measured = nil
        model = nil
    }

    func update() {
        guard let model else { return }
        let time = now()
        if time - lastChecked >= 1 {
            lastChecked = time
            if isGranted(model.permission) { return close() }
        }
        guard model.stage != .dragging else { return schedule(after: 0.25) }
        let desktop = desktop()
        if !desktop.isSettingsRunning, hasSeenSettings || time - lastSeen > 15 { return close() }
        guard let settings = desktop.settings else {
            if time - lastSeen > Self.patience { return close() }
            panel?.orderOut(nil)
            return schedule(after: 0.5)
        }
        hasSeenSettings = true
        lastSeen = time
        if settings != lastSettings { lastMoved = time }
        lastSettings = settings
        guard desktop.isInFront, let screen = screen(for: settings) else {
            panel?.orderOut(nil)
            return schedule(after: 0.25)
        }
        place(model, settings: settings, screen: screen)
        if let placement, !desktop.questions.contains(where: placement.frame.intersects) {
            show(model)
        } else {
            panel?.orderOut(nil)
        }
        schedule(after: time - lastMoved < 0.5 ? 1 / 60 : 0.1)
    }

    func dragEnded(accepted: Bool, at point: NSPoint) {
        model?.dragEnded(accepted: accepted, overSettings: lastSettings?.contains(point) == true)
        update()
    }

    private func screen(for settings: CGRect) -> CGRect? {
        screens().max { area($0.intersection(settings)) < area($1.intersection(settings)) }
    }

    private func area(_ rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }

    private func place(_ model: PermissionGuideModel, settings: CGRect, screen: CGRect) {
        if measured != model.stage {
            measured = model.stage
            for width in [PermissionGuidePlacement.wide, PermissionGuidePlacement.narrow] {
                let sample = NSHostingView(rootView: view(model, width: width))
                heights[width] = sample.fittingSize.height.rounded(.up)
            }
        }
        let placement = PermissionGuidePlacement.fit(settings: settings, screen: screen) {
            heights[$0] ?? 0
        }
        self.placement = placement
        if model.side != placement.side { model.side = placement.side }
    }

    private func show(_ model: PermissionGuideModel) {
        guard let placement else { return }
        let width = PermissionGuidePlacement.width(for: placement.side)
        let panel = panel ?? PermissionGuidePanel()
        if panel.guideWidth != width {
            panel.guideWidth = width
            panel.contentView = PermissionGuideHost(rootView: view(model, width: width))
        }
        if panel.frame != placement.frame { panel.setFrame(placement.frame, display: true) }
        let isNew = self.panel == nil
        self.panel = panel
        guard schedules, !panel.isVisible else { return }
        panel.orderFrontRegardless()
        if isNew {
            NSAccessibility.post(
                element: panel,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: "\(model.title). \(model.detail)",
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ]
            )
        }
    }

    private func view(_ model: PermissionGuideModel, width: CGFloat) -> PermissionGuideView {
        PermissionGuideView(
            model: model,
            width: width,
            onDragEnd: { [weak self] in self?.dragEnded(accepted: $0, at: $1) },
            onClose: { [weak self] in self?.close() }
        )
    }

    private func schedule(after delay: TimeInterval) {
        timer?.invalidate()
        timer = nil
        guard schedules, isOpen else { return }
        let next = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        next.tolerance = delay / 5
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }
}

final class PermissionGuideHost: NSHostingView<PermissionGuideView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class PermissionGuidePanel: NSPanel {
    var guideWidth: CGFloat = 0

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        title = "Recall permission help"
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { true }
}
