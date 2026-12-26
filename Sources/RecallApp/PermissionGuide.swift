import AppKit
import RecallKit
import SwiftUI
import os

@MainActor
final class PermissionGuide {
    static let shared = PermissionGuide()
    static let guided: Set<Permission> = [.accessibility, .screenRecording]
    static let patience: TimeInterval = 300
    static let longest: TimeInterval = 900
    static let dropPatience: TimeInterval = 20

    var openSettings: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var isGranted: (Permission) -> Bool = { Permissions.current().state(of: $0) == .granted }
    var isPartial: (Permission) -> Bool = {
        $0 == .accessibility && EveryAppAccess.readsOnlyChosenApps()
    }
    var way: (Permission) -> PermissionGuideModel.Way = { .into($0) }
    var desktop: () -> PermissionGuideDesktop = { PermissionGuideDesktop.current() }
    var screens: () -> [CGRect] = { NSScreen.screens.map(\.visibleFrame) }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var bundle = Bundle.main.bundleURL
    var isTemporary: (URL) -> Bool = { PermissionGuideModel.isTemporary($0) }
    var clearOldEntry: @Sendable (Permission, @Sendable () -> Bool) -> PermissionEntry.Outcome = {
        PermissionEntry.live.clear($0, isStillWanted: $1)
    }
    var schedules = true
    var displays = true

    private(set) var model: PermissionGuideModel?
    private(set) var panel: PermissionGuidePanel?
    private(set) var placement: PermissionGuidePlacement?
    private var clearing: OSAllocatedUnfairLock<Bool>?
    private(set) var isShown = false
    private var hasNewSteps = false
    private var timer: Timer?
    private var lastSettings: CGRect?
    private var lastSeen: TimeInterval = 0
    private var opened: TimeInterval = 0
    private var lastMoved: TimeInterval = -.infinity
    private var waitingSince: TimeInterval?
    private var lastChecked: TimeInterval = -.infinity
    private var hasSeenSettings = false
    private var heights: [PermissionGuideModel.Stage: [CGFloat: CGFloat]] = [:]

    var isOpen: Bool { model != nil }
    var isWatching: Bool { timer != nil }

    func open(_ permission: Permission) {
        guard let url = permission.settingsURL else { return }
        openSettings(url)
        guard Self.guided.contains(permission), needsHelp(permission) else { return close() }
        if model?.permission == permission {
            opened = now()
            lastSeen = opened
            return
        }
        close()
        let name = FileManager.default.displayName(atPath: bundle.path)
        model = PermissionGuideModel(
            permission: permission,
            bundle: bundle,
            name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name,
            isTemporary: isTemporary(bundle),
            way: way(permission)
        )
        if let model { noticePartial(model) }
        hasSeenSettings = false
        lastSeen = now()
        opened = lastSeen
        lastMoved = -.infinity
        lastChecked = -.infinity
        waitingSince = nil
        schedule(after: 0.1)
    }

    private func noticePartial(_ model: PermissionGuideModel) {
        guard model.way == .override, !model.removesFirst, isGranted(model.permission),
            isPartial(model.permission)
        else { return }
        model.askToRemove()
        heights = [:]
        hasNewSteps = true
    }

    private func needsHelp(_ permission: Permission) -> Bool {
        !isGranted(permission) || isPartial(permission)
    }

    func begin(_ permission: Permission) async {
        guard Self.guided.contains(permission), !isGranted(permission), !isTemporary(bundle),
            model?.permission != permission || model?.hasTriedClearing == false
        else { return open(permission) }
        guard clearing == nil else { return }
        let wanted = OSAllocatedUnfairLock(initialState: true)
        clearing = wanted
        let clear = clearOldEntry
        let outcome = await Task.detached {
            clear(permission) { wanted.withLock { $0 } }
        }.value
        clearing = nil
        guard wanted.withLock({ $0 }) else { return }
        if model?.permission == permission, !isGranted(permission) { close() }
        open(permission)
        model?.hasTriedClearing = true
        switch outcome {
        case .cleared, .refused: break
        case _ where model?.removesFirst == true: break
        case .alreadyAllowed: model?.askToReopen()
        case .failed: model?.askToRemove()
        case .openFromFinder: model?.askToOpenFromFinder()
        }
    }

    func close() {
        clearing?.withLock { $0 = false }
        timer?.invalidate()
        timer = nil
        hide()
        panel?.contentView = nil
        panel = nil
        placement = nil
        lastSettings = nil
        heights = [:]
        hasNewSteps = false
        PermissionGuideDesktop.forgetNames()
        model = nil
    }

    func update() {
        guard let model else { return }
        let time = now()
        if time - lastChecked >= 1 {
            lastChecked = time
            if !needsHelp(model.permission) { return close() }
            noticePartial(model)
        }
        guard model.stage != .dragging else { return schedule(after: 0.25) }
        guard time - opened < Self.longest, time - lastSeen < Self.patience else { return close() }
        let desktop = desktop()
        if !desktop.isSettingsRunning, hasSeenSettings || time - lastSeen > 15 { return close() }
        explainIfNothingHappened(model, desktop: desktop, time: time)
        guard let settings = desktop.settings else {
            hide()
            return schedule(after: 0.5)
        }
        hasSeenSettings = true
        if desktop.isInFront { lastSeen = time }
        if settings != lastSettings { lastMoved = time }
        lastSettings = settings
        guard desktop.isInFront, let screen = screen(for: settings) else {
            hide()
            return schedule(after: 0.5)
        }
        place(model, settings: settings, screen: screen)
        if let placement, !desktop.questions.contains(where: placement.frame.intersects) {
            show(model)
        } else {
            hide()
        }
        schedule(after: time - lastMoved < 0.5 ? 1 / 60 : 0.1)
    }

    func dragEnded(accepted: Bool, at point: NSPoint) {
        model?.dragEnded(accepted: accepted, overSettings: lastSettings?.contains(point) == true)
        waitingSince = nil
        update()
    }

    private func explainIfNothingHappened(
        _ model: PermissionGuideModel,
        desktop: PermissionGuideDesktop,
        time: TimeInterval
    ) {
        guard model.stage == .dropped, model.permission == .accessibility else {
            waitingSince = nil
            return
        }
        guard desktop.isInFront, desktop.questions.isEmpty, let waitingSince else {
            waitingSince = time
            return
        }
        if time - waitingSince >= Self.dropPatience { model.showSteps() }
    }

    private func hide() {
        isShown = false
        panel?.orderOut(nil)
    }

    private func screen(for settings: CGRect) -> CGRect? {
        screens().max { area($0.intersection(settings)) < area($1.intersection(settings)) }
    }

    private func area(_ rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }

    private func place(_ model: PermissionGuideModel, settings: CGRect, screen: CGRect) {
        if heights.isEmpty { heights = measure(model) }
        let placement = PermissionGuidePlacement.fit(
            settings: settings,
            screen: screen,
            besideFirst: model.way == .override,
            height: { [heights] in heights[model.stage]?[$0] ?? 0 },
            tallest: { [heights] width in heights.values.compactMap { $0[width] }.max() ?? 0 }
        )
        self.placement = placement
        if model.side != placement.side { model.side = placement.side }
    }

    private func measure(
        _ model: PermissionGuideModel
    ) -> [PermissionGuideModel.Stage: [CGFloat: CGFloat]] {
        var found: [PermissionGuideModel.Stage: [CGFloat: CGFloat]] = [:]
        for stage in model.stages {
            let sample = model.sample(at: stage)
            for side in [PermissionGuidePlacement.Side.below, .right] {
                sample.side = side
                let width = PermissionGuidePlacement.width(for: side)
                let host = NSHostingView(rootView: view(sample, width: width))
                found[stage, default: [:]][width] = host.fittingSize.height.rounded(.up)
            }
        }
        return found
    }

    private func show(_ model: PermissionGuideModel) {
        guard let placement else { return }
        let width = PermissionGuidePlacement.width(for: placement.side)
        let panel = panel ?? PermissionGuidePanel()
        if panel.guideWidth != width {
            panel.guideWidth = width
            let host = PermissionGuideHost(rootView: view(model, width: width))
            host.sizingOptions = []
            panel.contentView = host
        }
        if panel.frame != placement.frame { panel.setFrame(placement.frame, display: true) }
        let isNew = self.panel == nil
        self.panel = panel
        isShown = true
        guard displays else { return }
        if !panel.isVisible { panel.orderFrontRegardless() }
        guard isNew || hasNewSteps else { return }
        hasNewSteps = false
        announce(model)
    }

    private func announce(_ model: PermissionGuideModel) {
        guard let panel else { return }
        NSAccessibility.post(
            element: panel,
            notification: .announcementRequested,
            userInfo: [
                .announcement: model.announcement,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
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
