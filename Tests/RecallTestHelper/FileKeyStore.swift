import Foundation
import RecallStorage

/// A key store that keeps each key in a file, so several processes can
/// share it the way they share the Keychain. Tests only. It never touches
/// the Keychain.
///
/// It has the same check-then-act hazard as the Keychain: reading and
/// saving are two separate steps that another process can run between.
/// `pauseAfterMissingRead` widens that gap on purpose, the way a slow
/// Keychain call would.
///
/// With `overwrites` set, saving replaces a key that is already there, the
/// way the old Keychain code did. Then only the cross-process lock keeps
/// racing processes on one key, which is what the race tests prove.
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
        // link() fails when the name already exists, so only one adder wins,
        // the same as SecItemAdd and errSecDuplicateItem.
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
