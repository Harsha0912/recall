import Foundation
import RecallCore

public enum Diversify {
    public static let perWindow = 2
    public static let nearDistance = 3

    private struct Window: Hashable {
        let app: String
        let title: String
        let host: String

        init(_ moment: Moment) {
            app = moment.appName
            title = moment.windowTitle
            host = moment.url.flatMap { URLComponents(string: $0)?.host?.lowercased() } ?? ""
        }
    }

    public static func apply(_ items: [SearchItem]) -> [SearchItem] {
        var kept: [SearchItem] = []
        var hashes: [UInt64?] = []
        var windows: [Window: [Int]] = [:]
        for item in items {
            guard case .screen(let moment) = item.source else {
                hashes.append(nil)
                kept.append(item)
                continue
            }
            let window = Window(moment)
            if let members = windows[window], members.count >= perWindow {
                kept[members[0]].similar += 1
                continue
            }
            let hash = SimHash.of(moment.text)
            if let hash, let match = hashes.firstIndex(where: { isNear($0, hash) }) {
                kept[match].similar += 1
                continue
            }
            hashes.append(hash)
            windows[window, default: []].append(kept.count)
            kept.append(item)
        }
        return kept
    }

    private static func isNear(_ kept: UInt64?, _ hash: UInt64) -> Bool {
        kept.map { SimHash.distance($0, hash) <= nearDistance } ?? false
    }
}
