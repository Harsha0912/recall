import Foundation

struct RecordingName: Hashable, Sendable {
    static let root = "recordings/"

    let owner: String
    let line: UUID
    let file: String

    init(owner: String, line: UUID, file: String) {
        self.owner = owner
        self.line = line
        self.file = file
    }

    init?(_ name: String) {
        let parts = name.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
            .map(String.init)
        guard parts.count == 4, parts[0] + "/" == Self.root, !parts[1].isEmpty, !parts[3].isEmpty,
            let line = UUID(uuidString: parts[2]), line.uuidString == parts[2]
        else { return nil }
        self.init(owner: parts[1], line: line, file: parts[3])
    }

    var text: String { "\(Self.root)\(owner)/\(line.uuidString)/\(file)" }
}
