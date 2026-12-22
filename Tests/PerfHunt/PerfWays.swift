@testable import RecallStorage

enum PerfWays {
    static func both(
        _ source: RecallDatabase,
        _ query: String,
        _ best: Int,
        _ newest: Int
    ) throws -> (hits: [SearchHit], unequal: Int) {
        let pages = try [true, false].map {
            try source.moments.bestAndNewest(query, best: best, newest: newest, inOnePass: $0)
        }
        let lines = try [true, false].map {
            try source.transcripts.bestAndNewest(query, best: best, newest: newest, inOnePass: $0)
        }
        let unequal =
            (pages[0].best == pages[1].best && pages[0].newest == pages[1].newest ? 0 : 1)
            + (lines[0].best == lines[1].best && lines[0].newest == lines[1].newest ? 0 : 1)
        return (pages.flatMap { $0.best + $0.newest }, unequal)
    }
}
