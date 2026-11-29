import Foundation
import Security

/// Keeps the database key in the macOS Keychain as a generic password item.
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
public struct KeychainKeyStore: KeyStore {
    /// The service name every Recall program uses. Matches the app's bundle ID.
    public static let defaultService = "io.github.harsha0912.recall"
    /// The account name for the database key item.
    public static let defaultAccount = "database-key"

    public let service: String
    public let account: String

    public init(service: String = defaultService, account: String = defaultAccount) {
        self.service = service
        self.account = account
    }

    public func readKey() throws -> Data? {
        var query = baseQuery
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            return result as? Data
        case errSecItemNotFound:
            return nil
        default:
            throw StorageError.keychain(status: status)
        }
    }

    public func writeKey(_ key: Data) throws {
        var newItem = baseQuery
        newItem[kSecValueData] = key
        newItem[kSecAttrLabel] = "Recall database key"

        let status = SecItemAdd(newItem as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let changes = [kSecValueData: key] as CFDictionary
            let updateStatus = SecItemUpdate(baseQuery as CFDictionary, changes)
            guard updateStatus == errSecSuccess else {
                throw StorageError.keychain(status: updateStatus)
            }
        } else if status != errSecSuccess {
            throw StorageError.keychain(status: status)
        }
    }

    /// Removes the key. Without it the database can never be opened again,
    /// so only call this when the database is being deleted too.
    public func deleteKey() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw StorageError.keychain(status: status)
        }
    }

    /// The fields that identify our one item.
    private var baseQuery: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
    }
}
