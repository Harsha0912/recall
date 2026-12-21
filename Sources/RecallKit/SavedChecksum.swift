import Darwin
import Foundation
import RecallDrive

enum SavedChecksum {
    static let attribute = "recall.drive-md5"

    static func read(for file: URL) throws -> String? {
        let stamp = try stamp(of: file)
        var buffer = [UInt8](repeating: 0, count: 256)
        let length = getxattr(file.path, attribute, &buffer, buffer.count, 0, XATTR_NOFOLLOW)
        guard length > 0 else { return nil }
        let parts = String(decoding: buffer.prefix(length), as: UTF8.self).split(separator: " ")
        guard parts.count == 2, parts[0] == stamp, parts[1].count == 32 else { return nil }
        return String(parts[1])
    }

    static func compute(for file: URL) throws -> String {
        let before = try stamp(of: file)
        let md5 = try DriveClient.md5(of: file)
        guard try stamp(of: file) == before else { throw CocoaError(.fileReadUnknown) }
        let value = Array("\(before) \(md5)".utf8)
        _ = setxattr(file.path, attribute, value, value.count, 0, XATTR_NOFOLLOW)
        return md5
    }

    private static func stamp(of file: URL) throws -> String {
        var info = stat()
        guard lstat(file.path, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let changed = info.st_mtimespec
        return "\(info.st_size):\(changed.tv_sec):\(changed.tv_nsec)"
    }
}
