import Foundation
import RecallDrive
import RecallKeychain
import RecallStorage

extension KeyName {
    public static let googleRefreshToken = KeyName(rawValue: "google-refresh-token")
}

extension TokenVault {
    public static func keychain(_ store: KeychainKeyStore = KeychainKeyStore()) -> TokenVault {
        TokenVault(
            read: {
                try store.readKey(named: .googleRefreshToken)
                    .map { String(decoding: $0, as: UTF8.self) }
            },
            save: { token in
                guard try store.addKey(Data(token.utf8), named: .googleRefreshToken) else {
                    throw StorageError.keyNotSaved(name: KeyName.googleRefreshToken.rawValue)
                }
            },
            remove: { try store.deleteKey(named: .googleRefreshToken) }
        )
    }
}
