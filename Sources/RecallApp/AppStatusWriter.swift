import Foundation
import OSLog
import RecallCore
import RecallKit
import RecallScreen

/// Tells `recall status` what the app is doing, through `app-status.json`.
///
/// `recall status` runs in a terminal and cannot ask macOS about Recall.app's
/// permissions, so the app writes them here with its state. It writes when
/// something changed, and otherwise at most every `AppStatus.heartbeat`
/// seconds. The file never holds captured text.
@MainActor
final class AppStatusWriter {
    private let dataDirectory: URL
    private let logger: Logger
    private var lastStatus: AppStatus?
    private var lastCaptureAt: Date?
    /// The latest "Name: status" lines from `LiveSources`, written with the
    /// next status.
    var sourceLines: [String]?

    init(dataDirectory: URL, logger: Logger) {
        self.dataDirectory = dataDirectory
        self.logger = logger
    }

    func captured(at date: Date) {
        lastCaptureAt = date
    }

    /// True when the next heartbeat write is close, so it is worth asking
    /// the sources for fresh status lines.
    var wantsSourceLines: Bool {
        guard let last = lastStatus else { return true }
        return Date().timeIntervalSince(last.writtenAt) > AppStatus.heartbeat / 2
    }

    func write(_ state: AppStatus.State, message: String? = nil) {
        let now = Date()
        let permissions = Permissions.current()
        let status = AppStatus(
            pid: ProcessInfo.processInfo.processIdentifier,
            version: RecallVersion.current,
            accessibilityTrusted: permissions.accessibility == .granted,
            state: state,
            message: message,
            lastCaptureAt: lastCaptureAt,
            writtenAt: now,
            screenRecording: permissions.screenRecording,
            microphone: permissions.microphone,
            sources: sourceLines
        )
        if let last = lastStatus,
            last.state == status.state,
            last.message == status.message,
            last.accessibilityTrusted == status.accessibilityTrusted,
            last.screenRecording == status.screenRecording,
            last.microphone == status.microphone,
            now.timeIntervalSince(last.writtenAt) < AppStatus.heartbeat
        {
            return
        }
        do {
            try AppStatusFile.write(status, in: dataDirectory)
            lastStatus = status
        } catch {
            logger.error("status write failed: \(String(describing: error), privacy: .public)")
        }
    }
}
