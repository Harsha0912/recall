import Foundation
import RecallKit

/// The "Recall app" part of `recall status`, read from the file the menu
/// bar app writes.
enum AppStatusLines {
    static func lines(in directory: URL) -> [String] {
        let status: AppStatus?
        do {
            status = try AppStatusFile.read(in: directory)
        } catch {
            return ["Recall app:    cannot read \(AppStatusFile.fileName): \(error)"]
        }
        guard let status else {
            return ["Recall app:    no status yet (the app has not run with this data folder)"]
        }
        if status.isStale() {
            return ["Recall app:    not running (last seen \(ago(status.writtenAt)))"]
        }
        var parts = ["\(status.state.rawValue)", "pid \(status.pid)", "version \(status.version)"]
        // The app rewrites the file at most every 30 s while nothing changes,
        // so say when the file was written rather than imply a capture time.
        parts.append("reported \(ago(status.writtenAt))")
        if let last = status.lastCaptureAt,
            status.writtenAt.timeIntervalSince(last) > AppStatus.heartbeat
        {
            parts.append("no capture since \(ago(last))")
        }
        if let until = status.pausedUntil {
            parts.append("until \(until.formatted(date: .omitted, time: .shortened))")
        }
        if let message = status.message {
            parts.append(message)
        }
        var lines = ["Recall app:    " + parts.joined(separator: ", ")]
        lines.append("  Permissions: " + permissions(of: status))
        for source in status.sources ?? [] {
            lines.append("  \(source)")
        }
        if let hotKeys = status.hotKeys, !hotKeys.isEmpty {
            lines.append("  Hot keys: " + hotKeys.joined(separator: ", "))
        }
        if let retention = status.retention {
            lines.append("  Retention: " + retention)
        }
        return lines
    }

    /// Milestone 1 builds only reported Accessibility, so the other two can
    /// be unknown.
    private static func permissions(of status: AppStatus) -> String {
        let accessibility = status.accessibilityTrusted ? "yes" : "no"
        let screen = status.screenRecording?.rawValue ?? "unknown"
        let microphone = status.microphone?.rawValue ?? "unknown"
        return
            "Accessibility \(accessibility), Screen Recording \(screen), Microphone \(microphone)"
    }

    private static func ago(_ date: Date) -> String {
        let seconds = Int(Date().timeIntervalSince(date))
        return seconds < 120 ? "\(seconds) s ago" : "\(seconds / 60) min ago"
    }
}
