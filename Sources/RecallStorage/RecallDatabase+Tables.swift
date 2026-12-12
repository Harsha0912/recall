import Foundation

extension RecallDatabase {
    static let tableQueries = [
        "SELECT 'bytes ' || name, sum(pgsize), NULL FROM dbstat GROUP BY name ORDER BY 2 DESC",
        "SELECT 'moments, updated', count(*), sum(updated_at IS NOT NULL) FROM moments",
        "SELECT 'text blocks, characters', count(*), sum(length(text)) FROM text_blocks",
        "SELECT 'moment blocks', count(*), NULL FROM moment_blocks",
        """
        SELECT 'last 24 hours ' || app_name, count(*), NULL FROM moments
        WHERE timestamp >= CAST(strftime('%s', 'now') AS REAL) - 86400
        GROUP BY app_name ORDER BY 2 DESC LIMIT 10
        """,
    ]

    public func tableLines() throws -> [String] {
        try database.locked {
            var lines: [String] = []
            for sql in Self.tableQueries {
                let statement = try database.prepare(sql)
                while try statement.step() {
                    let values = (0..<3).compactMap { statement.string(at: $0) }
                    lines.append(values.joined(separator: "  "))
                }
            }
            return lines
        }
    }
}
