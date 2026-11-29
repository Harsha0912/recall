import Foundation

/// What the menu bar app is doing, written to `<data folder>/app-status.json`.
///
/// `recall status` runs inside a terminal, so asking macOS "do I have the
/// Accessibility permission?" there answers for the terminal, not for
/// Recall.app. The app writes this small file instead, and the CLI reads it.
/// It holds no captured text.
public struct AppStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case starting
        case recording
        case paused
        case needsPermission = "needs-permission"
        case error
    }

    public var pid: Int32
    public var version: String
    public var accessibilityTrusted: Bool
    public var state: State
    /// The error text when `state` is `error`, or why the app paused itself
    /// (such as "screen locked") when `state` is `paused`.
    public var message: String?
    public var lastCaptureAt: Date?
    public var writtenAt: Date
    /// Screen Recording and Microphone for the app. Nil in files written by
    /// milestone 1 builds, which did not report them.
    public var screenRecording: PermissionState?
    public var microphone: PermissionState?
    /// One "Name: status" line per capture source (see `LiveSources`).
    public var sources: [String]?
    /// When a timed pause from the menu ends. Nil for an open-ended pause.
    public var pausedUntil: Date?
    /// The last retention run, as one line (see `RetentionReport.summary`).
    public var retention: String?
    /// One "Action: keys" line per global hot key, or why it is missing.
    public var hotKeys: [String]?
    /// The last discard request from `control.json` the app carried out,
    /// so `recall delete` can see that memory was cleared.
    public var buffersDiscardedAt: Date?

    public init(
        pid: Int32,
        version: String,
        accessibilityTrusted: Bool,
        state: State,
        message: String? = nil,
        lastCaptureAt: Date? = nil,
        writtenAt: Date,
        screenRecording: PermissionState? = nil,
        microphone: PermissionState? = nil,
        sources: [String]? = nil,
        pausedUntil: Date? = nil,
        retention: String? = nil,
        hotKeys: [String]? = nil,
        buffersDiscardedAt: Date? = nil
    ) {
        self.pid = pid
        self.version = version
        self.accessibilityTrusted = accessibilityTrusted
        self.state = state
        self.message = message
        self.lastCaptureAt = lastCaptureAt
        self.writtenAt = writtenAt
        self.screenRecording = screenRecording
        self.microphone = microphone
        self.sources = sources
        self.pausedUntil = pausedUntil
        self.retention = retention
        self.hotKeys = hotKeys
        self.buffersDiscardedAt = buffersDiscardedAt
    }

    /// The app rewrites the file at least this often while it runs.
    public static let heartbeat: TimeInterval = 30

    /// True when the file no longer describes a running app: its process is
    /// gone, or it has not written for several heartbeats (the app hangs).
    ///
    /// `isRunning` is a parameter so tests can pretend a process exists.
    public func isStale(
        now: Date = Date(),
        isRunning: (Int32) -> Bool = AppStatus.processIsRunning
    ) -> Bool {
        !isRunning(pid) || now.timeIntervalSince(writtenAt) > 4 * Self.heartbeat
    }

    /// `kill` with signal 0 sends nothing; it only checks that the process exists.
    public static func processIsRunning(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}

/// Reads and writes `app-status.json`.
public enum AppStatusFile {
    public static let fileName = "app-status.json"

    public static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(fileName)
    }

    /// Writes the file readable by this user only (0600). Creates the data
    /// folder (0700) if it is missing.
    public static func write(_ status: AppStatus, in dataDirectory: URL) throws {
        try FileManager.default.createDirectory(
            at: dataDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let fileURL = url(in: dataDirectory)
        try encoder.encode(status).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
    }

    /// The last status the app wrote, or nil when there is no file.
    public static func read(in dataDirectory: URL) throws -> AppStatus? {
        let fileURL = url(in: dataDirectory)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AppStatus.self, from: Data(contentsOf: fileURL))
    }
}
