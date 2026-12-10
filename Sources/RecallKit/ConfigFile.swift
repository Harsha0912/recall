import Foundation
import RecallCore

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
}

public struct ConfigFileError: Error, Equatable, CustomStringConvertible {
    public var path: String
    public var reason: String

    public var description: String {
        "Cannot use \(path): \(reason) Fix or delete the file."
    }
}
