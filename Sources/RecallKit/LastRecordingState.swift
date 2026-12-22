import Foundation
import RecallCore
import os

final class LastRecordingState: Sendable {
    private struct Entry: Sendable {
        weak var last: LastRecordingState?
    }

    private static let entries = OSAllocatedUnfairLock(initialState: [String: Entry]())

    private let saved = OSAllocatedUnfairLock<RecordingState?>(initialState: nil)

    var state: RecordingState? { saved.withLock { $0 } }

    static func watched(_ file: URL) -> LastRecordingState? {
        let path = file.standardizedFileURL.path
        return entries.withLock { $0[path]?.last }
    }

    static func watch(_ file: URL) -> LastRecordingState {
        let path = file.standardizedFileURL.path
        return entries.withLock { entries in
            if let last = entries[path]?.last { return last }
            entries = entries.filter { $0.value.last != nil }
            let last = LastRecordingState()
            entries[path] = Entry(last: last)
            return last
        }
    }

    func follow(
        _ read: @Sendable (RecordingState?) throws -> RecordingState
    ) throws -> RecordingState {
        try saved.withLock { last in
            do {
                let state = try read(last)
                last = state
                return state
            } catch {
                last = .notSaved
                throw error
            }
        }
    }
}
