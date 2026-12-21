import Foundation
import RecallKeychain
import RecallStorage

package struct RemoteAuthorizationStore {
    package let read: (UUID) throws -> Data?
    package let add: (UUID, Data) throws -> Bool
    package let remove: (UUID) throws -> Void

    package init(
        read: @escaping (UUID) throws -> Data?,
        add: @escaping (UUID, Data) throws -> Bool,
        remove: @escaping (UUID) throws -> Void
    ) {
        self.read = read
        self.add = add
        self.remove = remove
    }

    package static var keychain: Self {
        let store = KeychainKeyStore(allowsInteraction: false)
        func name(_ id: UUID) -> KeyName {
            KeyName(rawValue: "remote-authorization-\(id.uuidString)")
        }
        return Self(
            read: { try store.readKey(named: name($0)) },
            add: { try store.addKey($1, named: name($0)) },
            remove: { try store.deleteKey(named: name($0)) }
        )
    }
}
