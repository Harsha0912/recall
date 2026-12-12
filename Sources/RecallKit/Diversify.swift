import Foundation
import RecallCore

public enum Diversify {
    public static let nearDistance = 3

    public static func apply(_ items: [SearchItem]) -> [SearchItem] {
        var kept: [SearchItem] = []
        var hashes: [UInt64?] = []
        for item in items {
            guard case .screen(let moment) = item.source else {
                hashes.append(nil)
                kept.append(item)
                continue
            }
            let hash = SimHash.of(moment.text)
            if let hash, let match = hashes.firstIndex(where: { isNear($0, hash) }) {
                kept[match].similar += 1
                continue
            }
            hashes.append(hash)
            kept.append(item)
        }
        return kept
    }

    private static func isNear(_ kept: UInt64?, _ hash: UInt64) -> Bool {
        kept.map { SimHash.distance($0, hash) <= nearDistance } ?? false
    }
}
