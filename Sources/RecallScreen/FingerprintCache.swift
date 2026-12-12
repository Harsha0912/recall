import Foundation

public struct FingerprintCache: Sendable {
    public static let defaultCapacity = 64

    public let capacity: Int
    private var momentIDs: [String: UUID] = [:]
    private var order: [String] = []

    public init(capacity: Int = FingerprintCache.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { order.count }

    public var fingerprintsOldestFirst: [String] { order }

    public mutating func lookUp(_ fingerprint: String) -> UUID? {
        guard let id = momentIDs[fingerprint] else { return nil }
        moveToNewest(fingerprint)
        return id
    }

    public mutating func insert(_ fingerprint: String, momentID: UUID) {
        if momentIDs.updateValue(momentID, forKey: fingerprint) != nil {
            moveToNewest(fingerprint)
            return
        }
        order.append(fingerprint)
        while order.count > capacity {
            let oldest = order.removeFirst()
            momentIDs.removeValue(forKey: oldest)
        }
    }

    public mutating func removeAll() {
        momentIDs.removeAll()
        order.removeAll()
    }

    private mutating func moveToNewest(_ fingerprint: String) {
        guard let index = order.firstIndex(of: fingerprint) else { return }
        order.remove(at: index)
        order.append(fingerprint)
    }
}
