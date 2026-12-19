import AppKit
import ApplicationServices
import SwiftUI

@MainActor
protocol ContextRangeInput: AnyObject {
    func start(_ deliver: @escaping @MainActor (ContextRangeGesture.Input) -> Void) -> Bool
    func stop()
}

@MainActor
@Observable
final class ContextRangeController {
    private(set) var state = ContextRangeState()
    private var readiness = ContextRangeAvailability.sessionUnavailable
    private(set) var result: String?
    var onChange: (ContextRangeMenu) -> Void = { _ in }
    var onCopied: () -> Void = {}
    var requestFrames: ((ClosedRange<Date>, @escaping @MainActor () -> Bool) -> Void)?
    private let input: any ContextRangeInput
    private let availability: () -> ContextRangeAvailability
    private let now: () -> Date
    private let uptime: () -> TimeInterval
    private var listeningSince: TimeInterval?
    private var epoch = UUID()
    private var saveEpoch = UUID()
    private let copy: (String) -> Bool

    init(
        input: any ContextRangeInput,
        availability: @escaping () -> ContextRangeAvailability,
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

    var available: Bool { enabled && readiness == .ready }
    var canRetry: Bool { available && !active && listeningSince == nil }

    var guidance: String {
        guard enabled else { return "Time marker is off." }
        switch readiness {
        case .starting:
            return "Recall is starting. Wait for recording to begin."
        case .paused:
            return "Recording is paused. Choose Resume Recording in the Recall menu."
        case .needsAccessibility:
            return
                "Time marking needs Accessibility. Choose Review Permissions in the Recall menu. Audio can still be recording."
        case .recordingUnavailable:
            return "Time marking is unavailable. Check the Recall menu for details."
        case .sessionUnavailable:
            return "Recall can’t verify this session. "
                + "Try again when your Mac is awake and unlocked."
        case .needsCalibration:
            return "Recording is on. Recall needs to confirm this Mac is unlocked. "
                + "Leave Recall open. It checks again after your next normal lock and unlock."
        case .ready:
            if active {
                return listeningSince == nil
                    ? "Marking now. Choose Stop and Copy to finish."
                    : "Marking now. Double-tap Fn or choose Stop and Copy to finish."
            }
            if canRetry {
                return "Recall couldn’t monitor Fn. No permission was requested. "
                    + "Choose Start Marking to mark manually."
            }
            return
                "Double-tap Fn to start. Look for Marking in the menu bar. If nothing happens, choose Start Marking."
        }
    }

    var menu: ContextRangeMenu {
        guard available else { return .off }
        return active ? .marking : .ready
    }

    func setEnabled(_ enabled: Bool) {
        suspend()
        state.setEnabled(enabled)
        refreshAvailability()
    }

    func refreshAvailability() {
        guard enabled else { return }
        let next = availability()
        guard next == .ready else {
            if available { suspend() }
            if readiness != next { readiness = next }
            return
        }
        guard !available else { return }
        readiness = .ready
        startListening()
        onChange(menu)
    }

    func retryDoubleFn() {
        guard canRetry else { return }
        refreshAvailability()
        guard canRetry else { return }
        result = nil
        startListening()
    }

    private func startListening() {
        let token = UUID()
        epoch = token
        let start = uptime()
        let installed = input.start { [weak self] event in
            guard let self, epoch == token else { return }
            receive(event)
        }
        guard epoch == token else { return }
        if installed {
            listeningSince = start
        } else {
            epoch = UUID()
            input.stop()
        }
    }

    func suspend() {
        epoch = UUID()
        if listeningSince != nil { input.stop() }
        listeningSince = nil
        readiness = .sessionUnavailable
        cancel()
    }

    func receive(_ event: ContextRangeGesture.Input) {
        guard available, let listeningSince else { return }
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
            result =
                "Copied the $recall-context command. Paste with Command-V, then review and send it in chat."
            onCopied()
            requestFrames?(range.bounds) { [weak self] in
                guard let self, saveEpoch == token, available else { return false }
                return availability() == .ready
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

    func start(_ deliver: @escaping @MainActor (ContextRangeGesture.Input) -> Void) -> Bool {
        stop()
        guard AXIsProcessTrusted() else { return false }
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
        return local != nil && global != nil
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
                "Mark part of a recording. Stopping copies only a $recall-context command with both times. Nothing is sent. This setting turns off when Recall quits."
            )
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if controller.enabled {
                Text(controller.result ?? controller.guidance)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(controller.active ? "Stop and Copy" : "Start Marking") {
                        controller.toggle()
                    }
                    .disabled(!controller.available)
                    if controller.active {
                        Button("Cancel", role: .cancel) { controller.cancelMarking() }
                    } else if controller.canRetry {
                        Button("Retry Double-Fn") { controller.retryDoubleFn() }
                    }
                }
                Text(
                    "With screen image sharing and a video trial on, copying may save overlapping video segments early, including frames outside the marked time. Pausing later keeps saved video."
                )
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { controller.refreshAvailability() }
    }
}
