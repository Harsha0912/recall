import Foundation
import Security

/// The three Keychain functions `KeychainKeyStore` uses, behind closures.
///
/// The app uses `.system`, the real functions. Tests build their own with
/// fakes that return codes such as errSecDuplicateItem, so the store's
/// logic is tested without ever touching the Keychain (and without the
/// password dialog an unsigned test binary can raise).
struct KeychainCalls: Sendable {
    var copyMatching: @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    var add: @Sendable (CFDictionary) -> OSStatus
    var delete: @Sendable (CFDictionary) -> OSStatus

    static let system = KeychainCalls(
        copyMatching: { SecItemCopyMatching($0, $1) },
        add: { SecItemAdd($0, nil) },
        delete: { SecItemDelete($0) }
    )
}
