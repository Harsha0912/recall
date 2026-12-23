import Foundation
import RecallDrive
import RecallStorage

struct StoredRecordings: Sendable {
    let owner: String
    private var lines: [UUID: [String: DriveFile]] = [:]

    init(_ files: [DriveFile], owner: String) {
        self.owner = owner
        for file in files {
            guard let name = RecordingName(file.name), name.owner == owner else { continue }
            if let other = lines[name.line]?[name.file], file.isOlder(than: other) { continue }
            lines[name.line, default: [:]][name.file] = file
        }
    }

    func names(of line: UUID) -> [RecordingName] {
        (lines[line] ?? [:]).keys.sorted().map {
            RecordingName(owner: owner, line: line, file: $0)
        }
    }

    func copy(of file: String, in line: UUID) -> DriveFile? { lines[line]?[file] }

    func copy(of file: String, outside line: UUID) -> DriveFile? {
        lines.filter { $0.key != line }.compactMap { $0.value[file] }.max { $0.isOlder(than: $1) }
    }

    func copy(of file: String, preferring line: UUID?) -> DriveFile? {
        line.flatMap { lines[$0]?[file] }
            ?? lines.values.compactMap { $0[file] }.max { $0.isOlder(than: $1) }
    }

    func count(outside line: UUID?) -> Int {
        lines.filter { line == nil || $0.key != line }.reduce(0) { $0 + $1.value.count }
    }
}

enum RecordingWork: Sendable {
    case upload(String, URL, bytes: Int64)
    case copy(String, DriveFile)

    var file: String {
        switch self {
        case .upload(let file, _, _), .copy(let file, _): file
        }
    }

    var bytes: Int64 {
        switch self {
        case .upload(_, _, let bytes): bytes
        case .copy(_, let copy): copy.size ?? 0
        }
    }
}

struct RecordingPlan: Sendable {
    var work: [RecordingWork] = []
    var settled: [String] = []
    var oldestWaiting: Date?
    var unchecked = 0
    var missing = 0

    mutating func wait(for recording: SavedRecording, with next: RecordingWork) {
        work.append(next)
        oldestWaiting = min(oldestWaiting ?? recording.startedAt, recording.startedAt)
    }
}

struct SideBySide: Sendable {
    static let width = 4

    var done = 0
    var error: (any Error)?
    var hasStopped = false

    static func run<Item: Sendable>(
        _ items: [Item],
        _ work: @escaping @Sendable (Item) async throws -> Void
    ) async -> SideBySide {
        await withTaskGroup(of: (any Error)?.self) { group in
            var result = SideBySide()
            var waiting = items[...]
            for item in waiting.prefix(width) {
                group.addTask { await failure(of: work, item) }
            }
            waiting = waiting.dropFirst(width)
            while let failure = await group.next() {
                if let failure {
                    let stops = stops(failure)
                    if stops || result.error == nil { result.error = failure }
                    result.hasStopped = result.hasStopped || stops
                } else {
                    result.done += 1
                }
                guard !result.hasStopped, let item = waiting.popFirst() else { continue }
                group.addTask { await Self.failure(of: work, item) }
            }
            return result
        }
    }

    private static func failure<Item: Sendable>(
        of work: @Sendable (Item) async throws -> Void,
        _ item: Item
    ) async -> (any Error)? {
        do {
            try await work(item)
            return nil
        } catch {
            return error
        }
    }

    private static func stops(_ error: any Error) -> Bool {
        switch error {
        case DriveError.uploadMismatch, DriveError.downloadMismatch: false
        case DriveError.http: DriveBackupStore.isPassing(error)
        case is DriveError, is URLError, is FullBackupError, is CancellationError: true
        default: false
        }
    }
}
