import AppKit
import RecallKit
import RecallStorage
import SwiftUI

@MainActor
final class KeepOpen: ObservableObject {
    @Published var on = false
}

struct PanelDisplay: Equatable {
    let id: CGDirectDisplayID
    let visible: NSRect
    let frame: NSRect

    init(id: CGDirectDisplayID, visible: NSRect, frame: NSRect? = nil) {
        self.id = id
        self.visible = visible
        self.frame = frame ?? visible
    }

    @MainActor
    init?(_ screen: NSScreen) {
        guard
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                as? NSNumber
        else { return nil }
        self.init(id: number.uint32Value, visible: screen.visibleFrame, frame: screen.frame)
    }

    static func under(_ point: NSPoint, in displays: [PanelDisplay]) -> PanelDisplay? {
        displays.first { $0.frame.contains(point) } ?? nearest(point, in: displays)
    }

    static func nearest(_ point: NSPoint, in displays: [PanelDisplay]) -> PanelDisplay? {
        func gap(_ rect: NSRect) -> CGFloat {
            let x = max(rect.minX - point.x, 0, point.x - rect.maxX)
            let y = max(rect.minY - point.y, 0, point.y - rect.maxY)
            return x * x + y * y
        }
        return displays.min { gap($0.visible) < gap($1.visible) }
    }
}

@MainActor
struct PanelPlaces {
    static let size = NSSize(width: 720, height: 490)

    private(set) var centers: [CGDirectDisplayID: NSPoint] = [:]

    func opening(on display: PanelDisplay) -> NSRect {
        let visible = display.visible
        let center =
            centers[display.id]
            ?? NSPoint(
                x: visible.midX,
                y: visible.maxY - Self.size.height / 2 - (visible.height - Self.size.height) * 0.32
            )
        return Self.place(Self.size, around: center, within: visible)
    }

    static func place(_ size: NSSize, around center: NSPoint, within visible: NSRect) -> NSRect {
        let width = min(size.width, max(0, visible.width - 20))
        let height = min(size.height, max(0, visible.height - 20))
        let x = min(max(center.x - width / 2, visible.minX + 10), visible.maxX - 10 - width)
        let y = min(max(center.y - height / 2, visible.minY + 10), visible.maxY - 10 - height)
        return NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }

    static func fitted(_ frame: NSRect, among displays: [PanelDisplay]) -> (
        frame: NSRect, display: PanelDisplay
    )? {
        let center = NSPoint(x: frame.midX, y: frame.midY)
        guard let display = PanelDisplay.under(center, in: displays) else { return nil }
        return (Self.place(frame.size, around: center, within: display.visible), display)
    }

    mutating func remember(_ frame: NSRect, on display: PanelDisplay) {
        centers[display.id] = NSPoint(x: frame.midX, y: frame.midY)
    }
}

@MainActor
final class SearchPanelController: NSObject, NSWindowDelegate {
    var openSettings: () -> Void = {}
    var openMenu: ((NSWindow) -> Void)?
    var recentOpened: @MainActor (SearchPanelModel, TimelineSession) -> Void = { _, _ in }
    var actions: @MainActor (SearchPanelModel) -> SearchSelectionActions = { model in
        SearchSelectionActions(viewTimeline: { [weak model] selected in
            model?.showTimeline(selected.items, canAccess: selected.canAccess)
        })
    }
    var displays: @MainActor () -> [PanelDisplay] = {
        NSScreen.screens.compactMap(PanelDisplay.init)
    }
    var hasModalWindow: @MainActor () -> Bool = { NSApp.modalWindow != nil }
    var frontmost: @MainActor () -> NSRunningApplication? = {
        NSWorkspace.shared.frontmostApplication
    }
    var pointer: @MainActor () -> NSPoint = { NSEvent.mouseLocation }
    var present: @MainActor (NSWindow) -> Void = { window in
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
    var restore: @MainActor (NSRunningApplication) -> Void = { $0.activate(options: []) }
    let keepOpen = KeepOpen()
    private(set) var window: SearchWindow?
    private(set) var model: SearchPanelModel?
    private(set) var places = PanelPlaces()
    static let memory: TimeInterval = 300
    var clock: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var left: (search: SearchPanelModel.Kept, at: TimeInterval)?
    private var previous: NSRunningApplication?
    private var watchers: [(NotificationCenter, any NSObjectProtocol)] = []

    func prepare(
        search: PanelSearch?,
        state: MenuState,
        settings: SettingsModel? = nil
    ) -> SearchPanelModel? {
        guard !state.isAway, !state.isAsleep else { return nil }
        if let model {
            if let settings {
                model.showSettings(settings, starting: false)
            } else if model.settings != nil {
                model.returnToSearch()
            } else if !keepOpen.on {
                model.back()
            }
            model.presented()
            return model
        }
        let model = SearchPanelModel()
        if settings == nil, let left, clock() - left.at < Self.memory {
            model.resume(left.search)
        }
        left = nil
        model.shortcutIssue = state.searchShortcutIssue
        model.update(state, search: search)
        if let settings { model.showSettings(settings, starting: true) }
        self.model = model
        return model
    }

    func show(
        search: PanelSearch?,
        state: MenuState,
        settings: SettingsModel? = nil,
        canAccess: @escaping @MainActor (CaptureContext) -> Bool
    ) {
        guard let model = prepare(search: search, state: state, settings: settings) else { return }
        if let window {
            if window.isKeyWindow { settings?.refresh() }
            present(window)
            return
        }
        if let front = frontmost(),
            front != NSRunningApplication.current
        {
            previous = front
        }
        let window = SearchWindow(
            contentRect: NSRect(origin: .zero, size: PanelPlaces.size),
            styleMask: [.borderless, .fullSizeContentView, .resizable],
            backing: .buffered,
            defer: false
        )
        self.window = window
        window.model = model
        window.title = "Recall Search"
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = false
        window.hasShadow = true
        window.level = .floating
        window.isRestorable = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        window.delegate = self
        window.keys = { [weak self] key, flags in self?.handle(key, flags) ?? false }
        window.suppressRepeat = { [weak self] code in self?.suppressRepeat(code) ?? false }
        let host = NSHostingView(
            rootView: content(model, in: window, canAccess: canAccess)
        )
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = NSSize(width: 620, height: 360)
        if let display = PanelDisplay.under(pointer(), in: displays()) {
            window.setFrame(places.opening(on: display), display: false)
        }
        watch()
        present(window)
    }

    private func watch() {
        let local = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        watchers = [
            (
                local,
                local.addObserver(
                    forName: NSApplication.didChangeScreenParametersNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.fit(remember: false) }
                }
            ),
            (
                local,
                local.addObserver(
                    forName: NSWindow.didBecomeKeyNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] note in
                    guard let other = note.object as? NSWindow else { return }
                    MainActor.assumeIsolated { self?.yieldToSetupWindow(other) }
                }
            ),
            (
                workspace,
                workspace.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] note in
                    let app =
                        note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    MainActor.assumeIsolated { self?.activated(app) }
                }
            ),
        ]
    }

    func yieldToSetupWindow(_ other: NSWindow) {
        guard let window, window !== other, keepOpen.on, model?.settings != nil,
            other.level == .normal, other.styleMask.contains(.titled)
        else { return }
        window.level = .normal
        if window.isVisible, other.isVisible {
            window.order(.below, relativeTo: other.windowNumber)
        }
    }

    func activated(_ app: NSRunningApplication?) {
        guard window != nil, let app, app != NSRunningApplication.current else { return }
        window?.level = .floating
        previous = app
    }

    func toggleKeepOpen() {
        keepOpen.on.toggle()
        if !keepOpen.on, let window, !window.isKeyWindow { dismiss() }
    }

    func fit(remember: Bool) {
        guard let window, let fitted = PanelPlaces.fitted(window.frame, among: displays()) else {
            return
        }
        if fitted.frame != window.frame { window.setFrame(fitted.frame, display: true) }
        if remember { places.remember(fitted.frame, on: fitted.display) }
    }

    func showRecent(
        search: PanelSearch?,
        state: MenuState,
        canAccess: @escaping @MainActor (CaptureContext) -> Bool
    ) {
        if let window, let model {
            model.returnToSearch()
            present(window)
        } else {
            show(search: search, state: state, canAccess: canAccess)
        }
        enterRecent()
    }

    func enterRecent() {
        guard let model else { return }
        let shown = model.timeline
        guard let session = model.showRecent(), session !== shown else { return }
        recentOpened(model, session)
    }

    func content(
        _ model: SearchPanelModel,
        in window: NSWindow,
        canAccess: @escaping @MainActor (CaptureContext) -> Bool
    ) -> SearchPanelView {
        model.access = { [weak self, weak window, weak model] in
            guard let window, window === self?.window, window.isVisible,
                let context = model?.search?.context
            else { return false }
            return canAccess(context)
        }
        return SearchPanelView(
            model: model,
            marks: model.marks,
            canAccess: { [weak self, weak window] context in
                guard let window, window === self?.window, window.isVisible else {
                    return false
                }
                return canAccess(context)
            },
            dismiss: { [weak self] in self?.dismiss(restore: true) },
            openSettings: { [weak self] in self?.openSettings() },
            openMenu: { [weak self, weak window] in
                guard let self, let window, window === self.window else { return }
                self.openMenu?(window)
            },
            actions: actions(model),
            replay: { [weak self] in self?.enterRecent() },
            keepOpen: keepOpen,
            toggleKeepOpen: { [weak self] in self?.toggleKeepOpen() },
            moved: { [weak self] in self?.fit(remember: true) }
        )
    }

    func update(_ state: MenuState, away: Bool, search: PanelSearch?) {
        if away || state.isAway || state.isAsleep || state.openFailure != nil { left = nil }
        guard let model else { return }
        let closed = model.search != nil && (!state.isDatabaseOpen || state.openFailure != nil)
        if away || state.isAway || state.isAsleep || closed {
            left = nil
            dismiss()
            return
        }
        model.settings?.state = state
        if model.shortcutIssue != state.searchShortcutIssue {
            model.shortcutIssue = state.searchShortcutIssue
        }
        model.update(state, search: search)
    }

    func suppressRepeat(_ code: UInt16) -> Bool {
        guard let model else { return false }
        if model.settings != nil { return code == 53 }
        if model.timeline != nil { return code == 46 || code == 49 || code == 53 }
        return model.detail != nil && (code == 49 || code == 53)
    }

    private var focusTakesArrows: Bool {
        guard let window, let focus = window.firstResponder, focus !== window,
            focus !== window.contentView
        else { return false }
        return (focus as? NSTextView)?.isFieldEditor != true
    }

    func handle(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> Bool {
        guard let model else { return false }
        if code == 13, flags == .command {
            dismiss(restore: true)
            return true
        }
        if model.settings != nil {
            guard code == 53, flags.isEmpty else { return false }
            if let shortcut = model.settings?.quickSearchShortcut, shortcut.listening {
                shortcut.cancel()
            } else {
                model.returnToSearch()
            }
            return true
        }
        if code == 43, flags == .command {
            openSettings()
            return true
        }
        if code == 15, flags == [.command, .option] {
            if let session = model.timeline, session.isRecent {
                model.closeTimeline()
            } else {
                enterRecent()
            }
            return true
        }
        if let timeline = model.timeline {
            if timeline.player.sound == .asking {
                guard flags.isEmpty else { return false }
                switch code {
                case 36, 48, 49, 76: return false
                case 46, 53: timeline.player.cancelSound()
                default: break
                }
                return true
            }
            if code == 36 || code == 49 || code == 76 {
                if timeline.player.backControlFocused {
                    guard flags.isEmpty else { return false }
                    model.closeTimeline()
                    return true
                }
                if timeline.player.soundControlFocused, timeline.player.hasSpeech {
                    guard flags.isEmpty else { return false }
                    timeline.player.toggleSound()
                    return true
                }
            }
            return model.timelineKey(code)
        }
        if code == 15, flags == .command {
            model.openTimeline()
            return true
        }
        if code == 8, flags == .command { return model.copyText() }
        let marks = model.marks
        guard flags.isEmpty else {
            guard model.detail == nil, !model.loading, !model.items.isEmpty else { return false }
            switch (code, flags) {
            case (125, .shift), (126, .shift):
                guard marks.phase == .idle else { return true }
                let end = marks.lead ?? model.selection
                model.move(end + (code == 125 ? 1 : -1) - model.selection)
                marks.extend(from: end, to: model.selection)
            case (36, .command), (76, .command):
                marks.toggle(at: model.selection)
            default: return false
            }
            return true
        }
        switch code {
        case 53:
            if model.detail != nil, let player = model.detailPlayer, player.sound == .asking {
                player.cancelSound()
            } else if model.detail != nil {
                model.back()
            } else if model.loading || !marks.escape() {
                dismiss(restore: true)
            }
        case 125, 126:
            guard model.detail == nil else {
                guard model.detailPlayer?.sound != .asking, !focusTakesArrows else { return false }
                model.step(code == 125 ? 1 : -1)
                return true
            }
            guard marks.phase == .idle else { return true }
            model.move(code == 125 ? 1 : -1)
            marks.cursorMoved()
        case 36, 76:
            guard model.detail == nil else {
                guard let player = model.detailPlayer, player.sound != .asking else { return false }
                return player.showNextMatch()
            }
            guard marks.phase == .idle else { return true }
            model.open()
        default: return false
        }
        return true
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let current = notification.object as? NSWindow, current === window else { return }
        model?.timeline?.player.opening?.cancel()
        current.level = .floating
        model?.settings?.refresh()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let current = notification.object as? NSWindow, current === window else { return }
        model?.timeline?.player.opening?.cancel()
        model?.settings?.quickSearchShortcut?.cancel()
        guard !keepOpen.on else { return }
        if model?.settings != nil, current.attachedSheet != nil || hasModalWindow() { return }
        let search = model?.kept
        dismiss()
        left = search.map { ($0, clock()) }
    }

    func dismiss(restore: Bool = false) {
        model?.settings?.quickSearchShortcut?.cancel()
        model?.closeTimeline()
        model?.pictures?.clear()
        left = nil
        model = nil
        keepOpen.on = false
        for (center, token) in watchers { center.removeObserver(token) }
        watchers = []
        guard let window else { return }
        window.delegate = nil
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        self.window = nil
        if restore, let previous, !previous.isTerminated {
            self.restore(previous)
        }
        previous = nil
    }
}

final class SearchWindow: NSPanel {
    weak var model: SearchPanelModel?
    var timelineKeyWindow: (NSWindow) -> Bool = { $0.isKeyWindow }
    var keys: ((UInt16, NSEvent.ModifierFlags) -> Bool)?
    var suppressRepeat: ((UInt16) -> Bool)?
    override var canBecomeKey: Bool { true }

    private var choseText = false
    private var pressed: String?
    private var swallowing = false

    private func copy() -> Bool {
        if let editor = firstResponder as? NSTextView {
            if choseText, editor.selectedRange().length > 0 {
                editor.copy(nil)
                return true
            }
        } else if model?.detail != nil {
            let before = NSPasteboard.general.changeCount
            _ = firstResponder?.tryToPerform(#selector(NSText.copy(_:)), with: nil)
            if NSPasteboard.general.changeCount != before { return true }
        }
        return keys?(8, .command) ?? false
    }

    private func noteTextChoice(_ event: NSEvent) {
        guard let editor = firstResponder as? NSTextView else { return }
        switch event.type {
        case .leftMouseDown, .leftMouseDragged:
            let point = editor.convert(event.locationInWindow, from: nil)
            if editor.visibleRect.contains(point) { choseText = true }
        case .keyDown:
            let moves: Set<UInt16> = [115, 119, 123, 124]
            if event.modifierFlags.contains(.shift), moves.contains(event.keyCode) {
                choseText = true
            }
        default: break
        }
    }

    func isLatePress(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            let place = model?.place
            if event.clickCount > 1, let pressed, pressed != place {
                swallowing = true
                return true
            }
            swallowing = false
            pressed = place
            return false
        case .leftMouseDragged: return swallowing
        case .leftMouseUp:
            defer { swallowing = false }
            return swallowing
        default: return false
        }
    }

    private func captureShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, isKeyWindow, let model = model?.settings,
            model.section == .advanced,
            let shortcut = model.quickSearchShortcut, shortcut.listening
        else { return false }
        if event.modifierFlags.intersection([.control, .command, .option, .shift]) == .command,
            let key = event.charactersIgnoringModifiers?.lowercased(), key == "c" || key == "w"
        {
            return false
        }
        return shortcut.record(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            repeated: event.isARepeat
        )
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.control, .command, .option, .shift])
        if event.type == .keyDown, !flags.isEmpty || (event.keyCode != 123 && event.keyCode != 124)
        {
            model?.timeline?.player.opening?.cancel()
        }
        if captureShortcut(event) { return true }
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            if key == "c", model?.settings == nil, model?.timeline == nil, copy() { return true }
            if key == "r", model?.settings == nil { return keys?(15, .command) ?? false }
            if key == "w" { return keys?(13, .command) ?? false }
            if key == "," { return keys?(43, .command) ?? false }
            if key == "c", model?.settings != nil {
                return firstResponder?.tryToPerform(#selector(NSText.copy(_:)), with: nil) ?? false
            }
            if let editor = firstResponder as? NSTextView {
                switch key {
                case "a":
                    editor.selectAll(nil)
                    choseText = true
                case "c": editor.copy(nil)
                case "v": editor.paste(nil)
                case "x": editor.cut(nil)
                case "z": editor.undoManager?.undo()
                default: return super.performKeyEquivalent(with: event)
                }
                return true
            }
        }
        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z",
            let editor = firstResponder as? NSTextView
        {
            editor.undoManager?.redo()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    static func blocksRepeat(_ code: UInt16, additional: ((UInt16) -> Bool)?) -> Bool {
        code == 36 || code == 76 || additional?(code) == true
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let previous = firstResponder
        let changed = super.makeFirstResponder(responder)
        if changed, previous !== firstResponder { choseText = false }
        if changed, previous !== firstResponder { model?.timeline?.player.opening?.cancel() }
        return changed
    }

    override func sendEvent(_ event: NSEvent) {
        if captureShortcut(event) { return }
        if isLatePress(event) { return }
        noteTextChoice(event)
        switch event.type {
        case .keyDown:
            let flags = event.modifierFlags.intersection([.control, .command, .option, .shift])
            let composing = (firstResponder as? NSTextView)?.hasMarkedText() == true
            if let opening = model?.visibleTimeline?.player.opening {
                if !composing, flags.isEmpty, event.keyCode == 123 || event.keyCode == 124 {
                    opening.step(event, in: self)
                    return
                }
                opening.cancel()
            }
            if composing { break }
            if event.isARepeat, flags.isEmpty,
                Self.blocksRepeat(event.keyCode, additional: suppressRepeat)
            {
                return
            }
            if keys?(event.keyCode, flags) == true { return }
        case .keyUp where event.keyCode == 124:
            model?.visibleTimeline?.player.opening?.release(at: event.timestamp)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .magnify,
            .swipe, .flagsChanged:
            model?.visibleTimeline?.player.opening?.cancel()
        default: break
        }
        super.sendEvent(event)
    }
}
