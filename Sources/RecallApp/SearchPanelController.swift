import AppKit
import RecallKit
import RecallStorage
import SwiftUI

@MainActor
final class SearchPanelController: NSObject, NSWindowDelegate {
    var openMenu: ((NSWindow) -> Void)?
    var recentOpened: @MainActor (SearchPanelModel, TimelineSession) -> Void = { _, _ in }
    var actions: @MainActor (SearchPanelModel) -> SearchSelectionActions = { model in
        SearchSelectionActions(viewTimeline: { [weak model] selected in
            model?.showTimeline(selected.items, canAccess: selected.canAccess)
        })
    }
    private var window: SearchWindow?
    private(set) var model: SearchPanelModel?
    private var previous: NSRunningApplication?

    func prepare(search: PanelSearch?, state: MenuState) -> SearchPanelModel? {
        guard !state.isAway, !state.isAsleep else { return nil }
        if let model {
            model.back()
            model.presented()
            return model
        }
        let model = SearchPanelModel()
        model.shortcutIssue = state.searchShortcutIssue
        model.update(state, search: search)
        self.model = model
        return model
    }

    func show(
        search: PanelSearch?,
        state: MenuState,
        canAccess: @escaping @MainActor (CaptureContext) -> Bool
    ) {
        guard let model = prepare(search: search, state: state) else { return }
        if let window {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }
        if let front = NSWorkspace.shared.frontmostApplication,
            front != NSRunningApplication.current
        {
            previous = front
        }
        let window = SearchWindow(
            contentRect: NSRect(origin: .zero, size: NSSize(width: 720, height: 490)),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.window = window
        window.title = "Recall Search"
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        window.hasShadow = true
        window.level = .floating
        window.isRestorable = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        window.delegate = self
        window.keys = { [weak self] key, flags in self?.handle(key, flags) ?? false }
        window.contentView = NSHostingView(
            rootView: content(model, in: window, canAccess: canAccess)
        )
        if let frame =
            (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main)?.visibleFrame
        {
            let width = min(720, frame.width - 20)
            let height = min(490, frame.height - 20)
            let rect = NSRect(
                x: frame.midX - width / 2,
                y: frame.maxY - height - (frame.height - height) * 0.32,
                width: width,
                height: height
            )
            window.setFrame(rect.integral, display: false)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func showRecent(
        search: PanelSearch?,
        state: MenuState,
        canAccess: @escaping @MainActor (CaptureContext) -> Bool
    ) {
        if let window, model != nil {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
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
        SearchPanelView(
            model: model,
            marks: model.marks,
            canAccess: { [weak self, weak window] context in
                guard let window, window === self?.window, window.isVisible else {
                    return false
                }
                return canAccess(context)
            },
            dismiss: { [weak self] in self?.dismiss(restore: true) },
            openMenu: { [weak self, weak window] in
                guard let self, let window, window === self.window else { return }
                self.openMenu?(window)
            },
            actions: actions(model),
            replay: { [weak self] in self?.enterRecent() }
        )
    }

    func update(_ state: MenuState, away: Bool, search: PanelSearch?) {
        guard let model else { return }
        let closed = model.search != nil && (!state.isDatabaseOpen || state.openFailure != nil)
        if away || state.isAway || state.isAsleep || closed {
            dismiss()
            return
        }
        model.update(state, search: search)
    }

    func handle(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> Bool {
        guard let model else { return false }
        if code == 13, flags == .command {
            dismiss(restore: true)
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
        if model.timeline != nil { return model.timelineKey(code) }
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
            if model.detail != nil {
                model.back()
            } else if model.loading || !marks.escape() {
                dismiss(restore: true)
            }
        case 125, 126:
            guard model.detail == nil else { return false }
            guard marks.phase == .idle else { return true }
            model.move(code == 125 ? 1 : -1)
            marks.cursorMoved()
        case 36, 76:
            guard model.detail == nil else { return false }
            guard marks.phase == .idle else { return true }
            model.open()
        default: return false
        }
        return true
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let current = notification.object as? NSWindow, current === window else { return }
        dismiss()
    }

    func dismiss(restore: Bool = false) {
        model?.closeTimeline()
        model = nil
        guard let window else { return }
        window.delegate = nil
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        self.window = nil
        if restore, let previous, !previous.isTerminated {
            previous.activate(options: [])
        }
        previous = nil
    }
}

final class SearchWindow: NSPanel {
    var keys: ((UInt16, NSEvent.ModifierFlags) -> Bool)?
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.control, .command, .option, .shift])
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            if key == "w" { return keys?(13, .command) ?? false }
            if let editor = firstResponder as? NSTextView {
                switch key {
                case "a": editor.selectAll(nil)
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

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown,
            (firstResponder as? NSTextView)?.hasMarkedText() != true
        {
            let flags = event.modifierFlags.intersection([.control, .command, .option, .shift])
            if event.isARepeat, flags.isEmpty, event.keyCode == 36 || event.keyCode == 76 { return }
            if keys?(event.keyCode, flags) == true { return }
        }
        super.sendEvent(event)
    }
}
