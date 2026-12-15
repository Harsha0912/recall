struct CaptureLine: Equatable {
    let source: String
    let status: String

    static func lines(_ sourceLines: [String]) -> [CaptureLine] {
        sourceLines.compactMap { line in
            guard !line.hasPrefix(" "), let colon = line.range(of: ": ") else { return nil }
            return CaptureLine(
                source: String(line[..<colon.lowerBound]),
                status: String(line[colon.upperBound...])
            )
        }
    }
}
