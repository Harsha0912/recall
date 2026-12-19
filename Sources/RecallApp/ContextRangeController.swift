import AppKit
import ApplicationServices
import SwiftUI

@MainActor
protocol ContextRangeInput: AnyObject {
    func start(_ deliver: @escaping @MainActor (ContextRangeGesture.Input) -> Void) -> String
    func stop()
}

@MainActor
@Observable
final class ContextRangeController {
    private(set) var state = ContextRangeState()
    private(set) var available = false
    private(set) var inputStatus = "Double-Fn is off."
    private(set) var result: String?
    var onChange: (ContextRangeMenu) -> Void = { _ in }
    var onCopied: () -> Void = {}
    var requestFrames: ((ClosedRange<Date>, @escaping @MainActor () -> Bool) -> Void)?
    private let input: any ContextRangeInput
    private let availability: () -> Bool
    private let now: () -> Date
    private let uptime: () -> TimeInterval
    private var listeningSince: TimeInterval?
    private var epoch = UUID()
    private var saveEpoch = UUID()
    private let copy: (String) -> Bool

    init(
        input: any ContextRangeInput,
        availability: @escaping () -> Bool,
        now: @escaping () -> Date = Date.init,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        copy: @escaping (String) -> Bool
    ) {
        self.input = input
        self.availability = availability
        self.now = now
        self.uptime = uptime
        self.copy = copy
    }

    var enabled: Bool { state.phase != .disabled }
    var active: Bool {
        if case .marking = state.phase { return true }
        return false
    }

    var menu: ContextRangeMenu {
        guard enabled && available else { return .off }
        return active ? .marking : .ready
    }

    func setEnabled(_ enabled: Bool) {
        suspend()
        state.setEnabled(enabled)
        refreshAvailability()
    }

    func refreshAvailability() {
        guard enabled, availability() else {
            if available { suspend() }
            inputStatus = enabled ? "Double-Fn is paused." : "Double-Fn is off."
            onChange(.off)
            return
        }
        guard !available else { return }
        available = true
        listeningSince = uptime()
        let token = UUID()
        epoch = token
        inputStatus = input.start { [weak self] event in
            guard let self, epoch == token else { return }
            receive(event)
        }
        onChange(menu)
    }

    func suspend() {
        epoch = UUID()
        if listeningSince != nil { input.stop() }
        listeningSince = nil
        available = false
        cancel()
    }

    func receive(_ event: ContextRangeGesture.Input) {
        guard enabled, available, let listeningSince else { return }
        let timestamp: TimeInterval
        switch event {
        case .interrupted:
            if state.pending { _ = state.receive(event, at: now(), available: available) }
            return
        case .fnDown(let time), .fnUp(let time):
            timestamp = time
        }
        let delay = uptime() - timestamp
        guard timestamp >= listeningSince, delay.isFinite, delay >= -0.1 else { return }
        let boundary = now().addingTimeInterval(-max(0, delay))
        refreshAvailability()
        finish(state.receive(event, at: boundary, available: available))
    }

    func toggle() {
        let boundary = now()
        refreshAvailability()
        finish(state.toggle(at: boundary, available: available))
    }

    func cancel() {
        saveEpoch = UUID()
        cancelMarking()
    }

    func cancelMarking() {
        state.cancel()
        result = nil
        onChange(menu)
    }

    func shutdown() { setEnabled(false) }

    private func finish(_ range: ContextRangeState.MarkedRange?) {
        let token = saveEpoch
        onChange(menu)
        if active { result = nil }
        guard let range, saveEpoch == token else { return }
        let copied = copy(range.command)
        guard saveEpoch == token else { return }
        if copied {
            result = "Context command copied. Paste it into your chat."
            onCopied()
            requestFrames?(range.bounds) { [weak self] in
                guard let self, saveEpoch == token, enabled, available else { return false }
                return availability()
            }
        } else {
            result = "Could not copy. Mark the interval again to retry."
        }
    }
}

@MainActor
final class ContextRangeMacInput: ContextRangeInput {
    private var local: Any?
    private var global: Any?

    func start(_ deliver: @escaping @MainActor (ContextRangeGesture.Input) -> Void) -> String {
        stop()
        guard AXIsProcessTrusted() else {
            return
                "Double-Fn is unavailable without existing event access. Use the manual controls below. No permission is requested."
        }
        let mask: NSEvent.EventTypeMask = [
            .flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown,
        ]
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            MainActor.assumeIsolated { deliver(Self.input(event)) }
            return event
        }
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
            MainActor.assumeIsolated { deliver(Self.input(event)) }
        }
        guard local != nil, global != nil else {
            stop()
            return "Double-Fn event access is unavailable. Use the manual controls below."
        }
        return
            "Double-tap Fn to mark the start. Double-tap again to copy the range. If macOS uses Fn for another shortcut, use the controls below."
    }

    func stop() {
        if let local { NSEvent.removeMonitor(local) }
        if let global { NSEvent.removeMonitor(global) }
        local = nil
        global = nil
    }

    private static func input(_ event: NSEvent) -> ContextRangeGesture.Input {
        let forbidden: NSEvent.ModifierFlags = [.shift, .control, .option, .command]
        guard event.type == .flagsChanged, event.keyCode == 63,
            event.modifierFlags.intersection(forbidden).isEmpty
        else { return .interrupted }
        return event.modifierFlags.contains(.function)
            ? .fnDown(event.timestamp) : .fnUp(event.timestamp)
    }
}

struct ContextRangeSettings: View {
    @Bindable var controller: ContextRangeController

    var body: some View {
        Section("Context time marker") {
            Toggle(
                "Enable double-Fn time marker",
                isOn: Binding(
                    get: { controller.enabled },
                    set: { controller.setEnabled($0) }
                )
            )
            Text(
                "Mark part of an existing recording. Stop copies only a $recall-context command with the start and end times. Nothing is sent. This setting resets when you quit."
            )
            .foregroundStyle(.secondary)
            if controller.enabled {
                Text(
                    "With screen image sharing and a video trial on, copying can save the current video segment early. This can include frames before and after the marked interval. Pausing later keeps saved video."
                )
                .foregroundStyle(.secondary)
                Text(controller.inputStatus).foregroundStyle(.secondary)
                if controller.active {
                    Label("Marking context interval", systemImage: "smallcircle.filled.circle")
                }
                HStack {
                    Button(controller.active ? "Stop and Copy" : "Start Marking") {
                        controller.toggle()
                    }
                    .disabled(!controller.available)
                    if controller.active {
                        Button("Cancel", role: .cancel) { controller.cancelMarking() }
                    }
                }
                if !controller.available {
                    Text(
                        "Requires active recording and a confirmed unlocked session. On some Macs this becomes available after the first normal lock and unlock while Recall is running."
                    )
                }
                if let result = controller.result { Text(result).foregroundStyle(.secondary) }
            }
        }
        .onAppear { controller.refreshAvailability() }
    }
}
