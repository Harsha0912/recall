import Foundation
import RecallStorage
import Security

/// Keeps Recall's keys in the macOS Keychain, one generic password item per
/// `KeyName`: account `database-key` for the database and `media-key` for
/// the audio and video files.
///
/// The menu bar app and the `recall` CLI are two programs that must both read
/// this one item without the Keychain asking the user for a password. Which
/// programs may read an item is decided when the item is created and by how
/// each program is code signed. ARCHITECTURE.md explains the rules; the
/// settings that matter are all public here so the wiring code can see them.
///
/// Where the item lives: we do not pass `kSecUseDataProtectionKeychain`, so
/// the item goes into the classic file-based login keychain
/// (`~/Library/Keychains/login.keychain-db`). That keychain ignores
/// `kSecAttrAccessible`, so we do not set it. It never syncs to iCloud, but
/// it IS a normal file in your home folder: Time Machine backs it up,
/// encrypted with your login password. Anyone with that backup and that
/// password can read the key, and with it a backed up `recall.db`.
public struct KeychainKeyStore: KeyStore, Sendable {
    /// The service name every Recall program uses. Matches the app's bundle ID.
    public static let standardService = "io.github.harsha0912.recall"
    /// Set this to another service name to test with throwaway keys. The
    /// app, every `recall` command and `scripts/uninstall.sh` all read it, so
    /// a test run never creates or reads the real keys.
    public static let environmentKey = "RECALL_KEYCHAIN_SERVICE"

    /// `RECALL_KEYCHAIN_SERVICE` when it is set, otherwise the standard name.
    public static var defaultService: String {
        service(from: ProcessInfo.processInfo.environment)
    }

    /// The service name for these environment variables. An empty value
    /// counts as unset.
    public static func service(from environment: [String: String]) -> String {
        guard let name = environment[environmentKey], !name.isEmpty else {
            return standardService
        }
        return name
    }
    /// The account name for the database key item.
    public static let defaultAccount = KeyName.database.rawValue

    public let service: String
    /// The Keychain functions this store calls. Tests pass fakes, so no
    /// test ever reaches the real Keychain.
    let calls: KeychainCalls

    public init(service: String = defaultService) {
        self.init(service: service, calls: .system)
    }

    init(service: String, calls: KeychainCalls) {
        self.service = service
        self.calls = calls
    }

    public func readKey(named name: KeyName) throws -> Data? {
        var query = baseQuery(name)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = calls.copyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            return result as? Data
        case errSecItemNotFound:
            return nil
        default:
            throw StorageError.keychain(status: status)
        }
    }

    /// Adds the key with SecItemAdd only. If the item already exists the
    /// Keychain says errSecDuplicateItem: another process saved its key
    /// first, so we return false and leave that key alone. There is no
    /// update path on purpose; replacing a key loses data.
    public func addKey(_ key: Data, named name: KeyName) throws -> Bool {
        var newItem = baseQuery(name)
        newItem[kSecValueData] = key
        newItem[kSecAttrLabel] = Self.label(for: name)

        let status = calls.add(newItem as CFDictionary)
        switch status {
        case errSecSuccess:
            return true
        case errSecDuplicateItem:
            return false
        default:
            throw StorageError.keychain(status: status)
        }
    }

    /// Removes one key. Without it the database or the media files can never
    /// be opened again, so only call this when they are being deleted too.
    public func deleteKey(named name: KeyName = .database) throws {
        let status = calls.delete(baseQuery(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw StorageError.keychain(status: status)
        }
    }

    /// The name people see in Keychain Access.
    static func label(for name: KeyName) -> String {
        switch name {
        case .database: "Recall database key"
        case .media: "Recall media key"
        default: "Recall \(name.rawValue)"
        }
    }

    /// The fields that identify one item.
    private func baseQuery(_ name: KeyName) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: name.rawValue,
        ]
    }
}
