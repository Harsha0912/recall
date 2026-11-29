/// Merges several ranked lists into one with reciprocal rank fusion (RRF).
///
/// Keyword search scores with bm25 and meaning search with cosine
/// similarity. The two numbers mean different things and cannot be added.
/// RRF ignores the numbers and uses only each item's place in each list:
///
///     score = sum over lists of 1 / (k + rank)    (rank starts at 1)
///
/// An item near the top of two lists beats one at the top of only one.
/// `k = 60` is the value from the original paper (Cormack, Clarke and
/// Büttcher, 2009); a bigger k flattens the difference between ranks.
public enum RankFusion {
    public static let k = 60.0

    /// Each list is a list of keys, best first. Returns every key once with
    /// its fused score, best first. Ties keep the order of first appearance.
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
