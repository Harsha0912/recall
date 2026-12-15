import Darwin
import Foundation
import RecallCore
import RecallStorage

public enum ConfigFile {
    public static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(UserSettings.fileName)
    }

    public static func exists(in dataDirectory: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url(in: dataDirectory).path)) != nil
    }

    public static func load(dataDirectory: URL) throws -> RecallConfig {
        let defaults = RecallConfig(dataDirectory: dataDirectory)
        let fileURL = url(in: dataDirectory)
        guard exists(in: dataDirectory) else {
            return defaults
        }
        do {
            let data = try Data(contentsOf: fileURL)
            return try UserSettings.decode(from: data).applied(to: defaults)
        } catch let error as UserSettingsError {
            throw ConfigFileError(path: fileURL.path, reason: error.description)
        } catch {
            throw ConfigFileError(path: fileURL.path, reason: error.localizedDescription)
        }
    }

    public static func setServerEnabled(_ enabled: Bool, dataDirectory: URL) throws {
        try ProcessLock.withConfigurationLock(in: dataDirectory, timeout: 0.25) {
            _ = try load(dataDirectory: dataDirectory)
            let fileURL = url(in: dataDirectory)
            var fields: [String: Any] = [:]
            if exists(in: dataDirectory) {
                let object = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL))
                fields = object as? [String: Any] ?? [:]
            }
            var server = fields["server"] as? [String: Any] ?? [:]
            server["enabled"] = enabled
            fields["server"] = server
            try encode(fields).write(to: fileURL, options: .atomic)
        }
    }

    @discardableResult
    public static func hideAppFromClaude(_ bundleID: String, dataDirectory: URL) throws -> Bool {
        try ProcessLock.withConfigurationLock(in: dataDirectory, timeout: 0.25) {
            let current = try load(dataDirectory: dataDirectory).claudeHidden.bundleIDs
            guard !current.contains(where: { $0.lowercased() == bundleID.lowercased() }) else {
                return false
            }
            let fileURL = url(in: dataDirectory)
            var fields: [String: Any] = [:]
            if exists(in: dataDirectory) {
                let object = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL))
                fields = object as? [String: Any] ?? [:]
            }
            fields["claudeHiddenBundleIDs"] = current + [bundleID]
            try encode(fields).write(to: fileURL, options: .atomic)
            return true
        }
    }

    private static func encode(_ fields: [String: Any]) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: fields,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    package struct BrowserAudio {
        package enum Failure: Error { case changed, requiresPrivateWindows, unsafeFile }
        package let enabled: Bool
        package let privateWindows: Bool
        private let directory: URL
        private let original: Data?

        package init(dataDirectory: URL) throws {
            directory = dataDirectory
            let data = try Self.read(ConfigFile.url(in: dataDirectory))
            original = data
            let settings = try data.map { try UserSettings.decode(from: $0) } ?? UserSettings()
            let config = try settings.applied(to: RecallConfig(dataDirectory: dataDirectory))
            enabled = config.exclusions.recordsUnverifiedBrowserAudio
            privateWindows = config.exclusions.recordsPrivateWindows
        }

        package func save(_ value: Bool) throws {
            guard !value || privateWindows else { throw Failure.requiresPrivateWindows }
            guard value != enabled else { return }
            guard let original,
                var fields = try JSONSerialization.jsonObject(with: original) as? [String: Any]
            else { throw Failure.unsafeFile }
            fields["recordUnverifiedBrowserAudio"] = value
            let updated = try ConfigFile.encode(fields)
            var expected = try UserSettings.decode(from: original)
            expected.recordUnverifiedBrowserAudio = value
            guard try UserSettings.decode(from: updated) == expected else {
                throw Failure.unsafeFile
            }
            let file = ConfigFile.url(in: directory)
            try ProcessLock.withConfigurationLock(in: directory, timeout: 0) {
                guard try Self.read(file) == original else { throw Failure.changed }
                try updated.write(to: file, options: .atomic)
            }
        }

        private static func read(_ file: URL) throws -> Data? {
            let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else {
                if errno == ENOENT { return nil }
                throw Failure.unsafeFile
            }
            let handle = FileHandle(fileDescriptor: fd)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
            else { throw Failure.unsafeFile }
            return try handle.readToEnd() ?? Data()
        }
    }
}

public struct ConfigFileError: Error, Equatable, CustomStringConvertible {
    public var path: String
    public var reason: String

    public var description: String {
        "Cannot use \(path): \(reason) Fix or delete the file."
    }
}
