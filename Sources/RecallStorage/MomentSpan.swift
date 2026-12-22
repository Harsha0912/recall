import Foundation
import RecallCore

struct MomentSpan {
    private var savedHere = 0.0
    private var counted: (version: Int64, longest: Double)?

    mutating func note(_ moment: Moment) {
        guard let end = moment.updatedAt else { return }
        savedHere = max(savedHere, end.timeIntervalSince(moment.timestamp))
    }

    mutating func count(longest: Double, version: Int64) {
        counted = (version, longest)
    }

    func longest(version: Int64) -> Double? {
        guard let counted, counted.version == version else { return nil }
        return max(savedHere, counted.longest)
    }
}

struct KnownApps {
    var names: NewestNames
    var version: Int64
    var deletions: Int64
}

extension Database {
    func deletions() throws -> Int64 {
        let statement = try prepare("SELECT generation FROM embedding_queue")
        return try statement.step() ? statement.int64(at: 0) : 0
    }

    func otherConnectionsVersion() throws -> Int64 {
        let statement = try prepare("PRAGMA data_version")
        guard try statement.step() else { return -1 }
        return statement.int64(at: 0)
    }

    func earliestStart(ofMomentsReaching start: Date) throws -> Double {
        guard let longest = try momentSpan.longest(version: otherConnectionsVersion()) else {
            return -.greatestFiniteMagnitude
        }
        return start.timeIntervalSince1970 - longest - 1
    }
}
