import Foundation

private struct ReportedRevision: Codable, Equatable, Sendable {
    let value: String?

    init(_ value: String) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

private extension KeyedDecodingContainer {
    func decodeIfPresent(_ type: ReportedRevision.Type, forKey key: Key) throws -> ReportedRevision?
    {
        guard contains(key) else { return nil }
        return try decode(type, forKey: key)
    }
}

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
    private var revision: ReportedRevision?
    private var verificationRevision: ReportedRevision?

    package var buildStamp: AppBuildStamp? {
        get {
            guard revision == nil || verificationRevision == nil else { return nil }
            return AppBuildStamp(
                revision: revision?.value,
                verificationRevision: verificationRevision?.value
            )
        }
        set {
            let field = newValue.map { ReportedRevision($0.revision) }
            revision = newValue?.verificationOnly == false ? field : nil
            verificationRevision = newValue?.verificationOnly == true ? field : nil
        }
    }

    public var accessibilityTrusted: Bool
    public var state: State
    public var message: String?
    public var lastCaptureAt: Date?
    public var writtenAt: Date
    public var screenRecording: PermissionState?
    public var microphone: PermissionState?
    public var sources: [String]?
    public var pausedUntil: Date?
    public var retention: String?
    public var hotKeys: [String]?
    public var buffersDiscardedAt: Date?
    public var lifecycle: LifecycleStatus?
    public var loginItem: LoginItemStatus?
    public var appPath: String?
    public var menuBarItemShown: Bool?
    public var recordsPrivateWindows: Bool?
    public var launchID: UUID?
    public var updateReady: Bool?
    public var appUpdate: AppUpdateReport?
    public var databaseSchema: Int?
    public var lastSavedAt: Date?
    public var databaseOpen: Bool?
    public var keychainBlocked: Bool?
    public var holdsUnsavedChoice: Bool?
    public var quitRefusedAt: Date?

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
        buffersDiscardedAt: Date? = nil,
        lifecycle: LifecycleStatus? = nil,
        loginItem: LoginItemStatus? = nil,
        appPath: String? = nil,
        menuBarItemShown: Bool? = nil,
        recordsPrivateWindows: Bool? = nil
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
        self.lifecycle = lifecycle
        self.loginItem = loginItem
        self.appPath = appPath
        self.menuBarItemShown = menuBarItemShown
        self.recordsPrivateWindows = recordsPrivateWindows
    }

    public static let heartbeat: TimeInterval = 30

    public func isStale(
        now: Date = Date(),
        isRunning: (Int32) -> Bool = AppStatus.processIsRunning
    ) -> Bool {
        !isRunning(pid) || now.timeIntervalSince(writtenAt) > 4 * Self.heartbeat
    }

    public static func processIsRunning(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}

public enum AppStatusFile {
    public static let fileName = "app-status.json"

    public static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(fileName)
    }

    public static func write(_ status: AppStatus, in dataDirectory: URL) throws {
        try writeJSON(status, to: url(in: dataDirectory))
    }

    public static func read(in dataDirectory: URL) throws -> AppStatus? {
        try readJSON(AppStatus.self, from: url(in: dataDirectory))
    }

    static func writeJSON(_ value: some Encodable, to fileURL: URL) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try encoded(value).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
    }

    static func encoded(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }

    static func readJSON<T: Decodable>(_ type: T.Type, from fileURL: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(contentsOf: fileURL))
    }
}
