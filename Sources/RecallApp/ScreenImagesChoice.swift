import Darwin
import Foundation

struct ScreenImagesChoice: Sendable {
    static let fileName = "screen-images.json"
    static let version = 1
    static let largest = 256

    let dataDirectory: URL

    var fileURL: URL { dataDirectory.appendingPathComponent(Self.fileName) }

    var isOn: Bool {
        var info = stat()
        guard lstat(fileURL.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_size <= Self.largest,
            let bytes = try? Data(contentsOf: fileURL),
            let saved = try? JSONDecoder().decode(Saved.self, from: bytes)
        else { return false }
        return saved.version == Self.version && saved.enabled
    }

    func save(_ enabled: Bool) throws {
        guard enabled else {
            guard unlink(fileURL.path) == 0 || errno == ENOENT else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return
        }
        let bytes = try JSONEncoder().encode(Saved(version: Self.version, enabled: true))
        let staging = dataDirectory.appendingPathComponent(".\(Self.fileName).\(UUID().uuidString)")
        guard
            FileManager.default.createFile(
                atPath: staging.path,
                contents: bytes,
                attributes: [.posixPermissions: 0o600]
            )
        else { throw CocoaError(.fileWriteUnknown) }
        guard rename(staging.path, fileURL.path) == 0 else {
            let failure = errno
            unlink(staging.path)
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
    }

    private struct Saved: Codable {
        let version: Int
        let enabled: Bool
    }
}
