import Foundation
import RecallCore

/// Reads `config.json` from the data folder and builds the settings the app
/// and the CLI run with.
public enum ConfigFile {
    /// Where the file lives for this data folder.
    public static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(UserSettings.fileName)
    }

    /// The defaults plus whatever `config.json` adds.
    ///
    /// No file means the defaults. A file that cannot be read or makes no
    /// sense throws `ConfigFileError`, never a silent fallback.
    public static func load(dataDirectory: URL) throws -> RecallConfig {
        let defaults = RecallConfig(dataDirectory: dataDirectory)
        let fileURL = url(in: dataDirectory)
        // attributesOfItem does not follow links, so a config.json link to a
        // missing file is read below and throws instead of meaning defaults.
        guard (try? FileManager.default.attributesOfItem(atPath: fileURL.path)) != nil else {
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
}

/// `config.json` exists but could not be used. The message names the file.
public struct ConfigFileError: Error, Equatable, CustomStringConvertible {
    public var path: String
    public var reason: String

    public var description: String {
        "Cannot use \(path): \(reason) Fix or delete the file."
    }
}
