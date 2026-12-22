import Foundation
import RecallStorage

public struct DatabaseFileWatch: Sendable {
    private let path: String
    private let identity: HistoryFileID

    public init?(dataDirectory: URL) {
        path = dataDirectory.appendingPathComponent(RecallDatabase.fileName).path
        guard let identity = HistoryFileID(path: path) else { return nil }
        self.identity = identity
    }

    public func isStillThere() -> Bool {
        HistoryFileID(path: path) == identity
    }
}
