public enum RankFusion {
    public nonisolated(unsafe) static var k = 10.0

    public static func fuse<Key: Hashable>(_ lists: [[Key]]) -> [(key: Key, score: Double)] {
        var scores: [Key: Double] = [:]
        var firstSeen: [Key: Int] = [:]
        var order = 0
        for list in lists {
            for (index, key) in list.enumerated() {
                scores[key, default: 0] += 1 / (k + Double(index + 1))
                if firstSeen[key] == nil {
                    firstSeen[key] = order
                    order += 1
                }
            }
        }
        return scores.map { (key: $0.key, score: $0.value) }
            .sorted { left, right in
                if left.score != right.score {
                    return left.score > right.score
                }
                return firstSeen[left.key, default: 0] < firstSeen[right.key, default: 0]
            }
    }
}
