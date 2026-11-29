import Foundation
import OSLog
import RecallCore
import RecallKit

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
    /// The last retention run, as one line.
    var retention: String?
    /// One line per hot key. Nil until the app has tried to register them.
    var hotKeys: [String]?
    /// The last `recall delete` request whose buffers the app dropped.
    var buffersDiscardedAt: Date?

    init(dataDirectory: URL, logger: Logger) {
        self.dataDirectory = dataDirectory
        self.logger = logger
    }

    func captured(at date: Date) {
        lastCaptureAt = date
    }

    func write(_ state: MenuState) {
        let now = Date()
        let permissions = Permissions.current()
        let (appState, message) = state.appStatus
        let status = AppStatus(
            pid: ProcessInfo.processInfo.processIdentifier,
            version: RecallVersion.current,
            accessibilityTrusted: permissions.accessibility == .granted,
            state: appState,
            message: message,
            lastCaptureAt: lastCaptureAt,
            writtenAt: now,
            screenRecording: permissions.screenRecording,
            microphone: permissions.microphone,
            sources: state.sourceLines.isEmpty ? nil : state.sourceLines,
            pausedUntil: state.control.paused ? state.pausedUntil : nil,
            retention: retention,
            hotKeys: hotKeys,
            buffersDiscardedAt: buffersDiscardedAt
        )
        if let last = lastStatus, Self.sameExceptTimes(last, status),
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

    /// True when only the write time or the capture time differ. A new
    /// capture alone is not worth a write; the heartbeat carries it.
    private static func sameExceptTimes(_ old: AppStatus, _ new: AppStatus) -> Bool {
        var adjusted = new
        adjusted.writtenAt = old.writtenAt
        adjusted.lastCaptureAt = old.lastCaptureAt
        return adjusted == old
    }
}
