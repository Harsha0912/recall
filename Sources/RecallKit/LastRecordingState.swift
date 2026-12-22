import Foundation
import RecallCore
import os

final class LastRecordingState: Sendable {
    struct Hold: Equatable, Sendable {
        let id = UUID()
        let until: Date?
    }

    private struct Entry: Sendable {
        weak var last: LastRecordingState?
    }

    private struct Memory: Sendable {
        var state: RecordingState?
        var hold: Hold? { didSet { if hold != oldValue { holdChanges += 1 } } }
        private(set) var holdChanges = 0
        var checks: [UUID: @Sendable () -> Void] = [:]
    }

    private static let entries = OSAllocatedUnfairLock(initialState: [String: Entry]())

    private let memory = OSAllocatedUnfairLock(initialState: Memory())

    var state: RecordingState? { memory.withLock { $0.state } }
    var hold: Hold? { memory.withLock { $0.hold } }
    var holdChanges: Int { memory.withLock { $0.holdChanges } }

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
        releasing saved: Hold? = nil,
        _ read: @Sendable (RecordingState?) throws -> RecordingState
    ) throws -> RecordingState {
        try memory.withLock { memory in
            do {
                let state = try read(memory.state)
                memory.state = state
                guard let hold = memory.hold else { return state }
                if hold == saved || state.keepsPause(until: hold.until) {
                    memory.hold = nil
                    return state
                }
                return state.held(until: hold.until)
            } catch {
                memory.state = memory.state?.afterFailedRead
                throw error
            }
        }
    }

    func keepPaused(until end: Date?) {
        let checks = memory.withLock { memory in
            memory.hold = Hold(until: end)
            return Array(memory.checks.values)
        }
        for check in checks { check() }
    }

    func release(_ hold: Hold) {
        let checks = memory.withLock { memory in
            if memory.hold == hold { memory.hold = nil }
            return Array(memory.checks.values)
        }
        for check in checks { check() }
    }

    func whenHeld(_ id: UUID, _ check: (@Sendable () -> Void)?) {
        memory.withLock { $0.checks[id] = check }
    }
}
