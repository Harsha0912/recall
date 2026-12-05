import Foundation
import RecallStorage

struct FileKeyStore: KeyStore {
    let folder: URL
    let pauseAfterMissingRead: TimeInterval
    let overwrites: Bool

    func readKey(named name: KeyName) throws -> Data? {
        let data = try? Data(contentsOf: url(for: name))
        if data == nil, pauseAfterMissingRead > 0 {
            Thread.sleep(forTimeInterval: pauseAfterMissingRead)
        }
        return data
    }

    func addKey(_ key: Data, named name: KeyName) throws -> Bool {
        let temporary = try writeTemporary(key)
        defer { unlink(temporary.path) }
        if overwrites {
            return rename(temporary.path, url(for: name).path) == 0
        }
        if link(temporary.path, url(for: name).path) == 0 {
            return true
        }
        guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return false
    }

    private func url(for name: KeyName) -> URL {
        folder.appendingPathComponent(name.rawValue)
    }

    private func writeTemporary(_ key: Data) throws -> URL {
        let temporary = folder.appendingPathComponent(".\(UUID().uuidString).partial")
        try key.write(to: temporary)
        return temporary
    }
}
