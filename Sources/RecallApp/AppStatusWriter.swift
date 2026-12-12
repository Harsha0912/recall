import Foundation
import OSLog
import RecallCore
import RecallKit

@MainActor
final class AppStatusWriter {
    private let dataDirectory: URL
    private let logger: Logger
    private var lastStatus: AppStatus?
    private var lastCaptureAt: Date?
    var retention: String?
    var hotKeys: [String]?
    var buffersDiscardedAt: Date?
    var lifecycle: LifecycleStatus?
    var loginItem: LoginItemStatus?
    private var loginItemReadAt = Date.distantPast
    private let readLoginItem: () -> LoginItemStatus
    private let appPath = LoginItemReport.appBundlePath()

    init(
        dataDirectory: URL,
        logger: Logger,
        readLoginItem: @escaping () -> LoginItemStatus = { LoginItem.system.status }
    ) {
        self.dataDirectory = dataDirectory
        self.logger = logger
        self.readLoginItem = readLoginItem
    }

    func captured(at date: Date) {
        lastCaptureAt = date
    }

    func write(_ state: MenuState) {
        let now = Date()
        let permissions = Permissions.current()
        let (appState, message) = state.appStatus
        if loginItem == nil || now.timeIntervalSince(loginItemReadAt) > 60 {
            loginItem = readLoginItem()
            loginItemReadAt = now
        }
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
            pausedUntil: state.control.pausedUntil,
            retention: retention,
            hotKeys: hotKeys,
            buffersDiscardedAt: buffersDiscardedAt,
            lifecycle: lifecycle,
            loginItem: loginItem,
            appPath: appPath,
            menuBarItemShown: state.menuBarItemShown,
            recordsPrivateWindows: state.recordsPrivateWindows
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

    private static func sameExceptTimes(_ old: AppStatus, _ new: AppStatus) -> Bool {
        var adjusted = new
        adjusted.writtenAt = old.writtenAt
        adjusted.lastCaptureAt = old.lastCaptureAt
        return adjusted == old
    }
}
