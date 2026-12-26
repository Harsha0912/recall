import Foundation
import RecallCore
import RecallKit

enum ControlLine {
    enum App {
        case neverRan
        case stopped(AppStatus.State)
        case silent(AppStatus.State)
        case unreadable
        case running(AppStatus)

        init(in directory: URL, now: Date = Date()) {
            do {
                guard let status = try AppStatusFile.read(in: directory) else {
                    self = .neverRan
                    return
                }
                if !AppStatus.processIsRunning(status.pid) {
                    self = .stopped(status.state)
                } else {
                    self = status.isStale(now: now) ? .silent(status.state) : .running(status)
                }
            } catch {
                self = .unreadable
            }
        }
    }

    static func lines(in directory: URL, state: RecordingState, now: Date = Date()) -> [String] {
        let config = try? ConfigFile.load(dataDirectory: directory)
        let allowsVideo = config?.visualRecord.enabled != false
        return lines(for: state, app: App(in: directory, now: now), allowsVideo: allowsVideo)
    }

    static func lines(for state: RecordingState, app: App, allowsVideo: Bool) -> [String] {
        let switches =
            [
                state.paused ? "paused" : (isRecording(app) ? "recording" : "not paused"),
                "call mode \(state.callMode ? "on" : "off")",
                "visual record \(state.visualRecordEnabled ? "on" : "off")",
            ]
            .joined(separator: ", ")
            + (state.microphoneEnabled || state.microphoneIsUnknown ? "" : ", microphone off")
        var lines = [switches]
        if state.videoIsUnknown, allowsVideo, !hasNeverRun(app) { lines.append(videoIsOff) }
        if state.microphoneIsUnknown, !hasNeverRun(app) { lines.append(microphoneIsOff) }
        guard !state.paused else { return lines }
        return lines
            + notes(
                on: app,
                recordsVideo: state.visualRecordEnabled && allowsVideo,
                recordsMicrophone: state.microphoneEnabled
            )
    }

    private static let videoIsOff =
        "Screen video is off because no choice is saved for it. "
        + "Choose it in Recall under Settings > Recording."

    private static let microphoneIsOff =
        "The microphone is off because no choice is saved for it. "
        + "Choose it in Recall under Settings > Calls & Sound."

    private static func hasNeverRun(_ app: App) -> Bool {
        if case .neverRan = app { true } else { false }
    }

    private static func isRecording(_ app: App) -> Bool {
        guard case .running(let status) = app else { return false }
        return status.state == .recording && status.accessibilityTrusted && status.message == nil
    }

    private static func notes(on app: App, recordsVideo: Bool, recordsMicrophone: Bool) -> [String]
    {
        switch app {
        case .neverRan:
            ["Recall.app has not run with this data folder, so it is not recording. Open Recall."]
        case .stopped(.error):
            [
                "Recall.app is not running, so it is not recording. It reported a problem before "
                    + "it stopped. Check that the data folder is complete, then open Recall."
            ]
        case .stopped:
            ["Recall.app is not running, so it is not recording. Open Recall to start."]
        case .silent(.error):
            [
                "Recall.app last reported a problem, so it may not be recording. "
                    + "Open the Recall menu to see it before you quit or reopen Recall."
            ]
        case .silent:
            [
                "Recall.app has stopped reporting, so it may not be recording. "
                    + "Look at the Recall menu. If it says Pause Not Saved, do not quit Recall, "
                    + "because that can lose the pause. Otherwise quit Recall if it is there, "
                    + "then open it."
            ]
        case .unreadable:
            ["Cannot tell whether Recall.app is recording. Look at the Recall menu."]
        case .running(let status):
            [
                progress(of: status),
                missing(
                    from: status,
                    recordsVideo: recordsVideo,
                    recordsMicrophone: recordsMicrophone
                ),
            ]
            .compactMap { $0 }
        }
    }

    private static func progress(of status: AppStatus) -> String? {
        switch status.state {
        case .recording:
            status.message.map { _ in
                "Recall.app may be missing some of what it should record. "
                    + "Open the Recall menu to see why."
            }
        case .needsPermission:
            nil
        case .starting, .paused:
            if let reason = status.message {
                "Recall.app is waiting (\(TerminalText.clean(reason))). "
                    + "It starts when that is over. If it does not, open the Recall menu."
            } else if status.state == .paused {
                "Recall.app is still paused. Check again in a moment with `recall status`. "
                    + "If it stays paused, open the Recall menu before you quit Recall."
            } else {
                "Recall.app is starting to record. Check again in a moment with `recall status`."
            }
        case .error:
            "Recall.app reported a problem, so it may not be recording. "
                + "Open the Recall menu to see it."
        }
    }

    private static func missing(
        from status: AppStatus,
        recordsVideo: Bool,
        recordsMicrophone: Bool
    ) -> String? {
        var parts: [String] = []
        if !status.accessibilityTrusted || status.state == .needsPermission {
            parts.append("screen text (needs Accessibility)")
        }
        if recordsVideo, let screen = status.screenRecording, screen != .granted {
            parts.append("screen video (needs Screen Recording)")
        }
        if recordsMicrophone, let microphone = status.microphone, microphone != .granted {
            parts.append("microphone (needs Microphone)")
        }
        guard !parts.isEmpty else { return nil }
        let isWaiting = status.state == .starting || status.state == .paused
        let hasAnyPermission =
            status.accessibilityTrusted || status.screenRecording == .granted
            || status.microphone == .granted
        let rest = hasAnyPermission && !isWaiting ? "Other recording may continue. " : ""
        return "Not being saved: \(parts.joined(separator: ", ")). \(rest)"
            + "Run `recall permissions` to see how to turn this on."
    }
}
