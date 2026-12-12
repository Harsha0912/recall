import Foundation
import Security

@testable import RecallKeychain

final class FakeKeychain: @unchecked Sendable {
    var items: [String: Data] = [:]
    var addedLabels: [String] = []
    var beforeAdd: () -> Void = {}
    var addStatus: OSStatus?
    var queries: [NSDictionary] = []
    private let lock = NSRecursiveLock()

    func store(allowsInteraction: Bool = true) -> KeychainKeyStore {
        KeychainKeyStore(
            service: "fake",
            calls: KeychainCalls(
                copyMatching: { query, result in self.copyMatching(query, result) },
                add: { item in self.add(item) },
                delete: { query in self.delete(query) }
            ),
            allowsInteraction: allowsInteraction
        )
    }

    private func account(_ query: CFDictionary) -> String {
        (query as NSDictionary)[kSecAttrAccount] as? String ?? ""
    }

    private func copyMatching(
        _ query: CFDictionary,
        _ result: UnsafeMutablePointer<CFTypeRef?>?
    ) -> OSStatus {
        lock.withLock {
            queries.append(query as NSDictionary)
            guard let data = items[account(query)] else { return errSecItemNotFound }
            result?.pointee = data as CFData
            return errSecSuccess
        }
    }

    private func add(_ item: CFDictionary) -> OSStatus {
        lock.withLock {
            beforeAdd()
            if let addStatus { return addStatus }
            let name = account(item)
            guard items[name] == nil else { return errSecDuplicateItem }
            let fields = item as NSDictionary
            items[name] = fields[kSecValueData] as? Data
            addedLabels.append(fields[kSecAttrLabel] as? String ?? "")
            return errSecSuccess
        }
    }

    private func delete(_ query: CFDictionary) -> OSStatus {
        lock.withLock {
            items.removeValue(forKey: account(query)) == nil ? errSecItemNotFound : errSecSuccess
        }
    }
}
