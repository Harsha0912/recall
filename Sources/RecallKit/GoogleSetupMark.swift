import Foundation

package enum GoogleSetupMark {
    static let fileName = "google-setup"

    package static func set(_ signIn: String, in dataDirectory: URL) throws {
        try FileManager.default.createDirectory(
            at: dataDirectory,
            withIntermediateDirectories: true
        )
        try Data(signIn.utf8).write(to: url(in: dataDirectory), options: .atomic)
    }

    package static func isFor(_ signIn: String?, in dataDirectory: URL) -> Bool {
        guard let signIn, let saved = try? Data(contentsOf: url(in: dataDirectory)) else {
            return false
        }
        return saved == Data(signIn.utf8)
    }

    package static func clear(in dataDirectory: URL) {
        try? FileManager.default.removeItem(at: url(in: dataDirectory))
    }

    private static func url(in dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent(fileName)
    }
}
