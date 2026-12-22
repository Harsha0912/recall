import Foundation
import RecallCore
import os

public struct RecordingControl: Sendable {
    public static let fileName = "control.json"

    public let dataDirectory: URL

    public init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

    public var fileURL: URL {
        dataDirectory.appendingPathComponent(Self.fileName)
    }

    public func read() throws -> RecordingState {
        do {
            return try JSONDecoder().decode(RecordingState.self, from: Data(contentsOf: fileURL))
        } catch CocoaError.fileReadNoSuchFile where controlIsMissing() {
            return RecordingState()
        } catch {
            throw RecordingControlError(path: fileURL.path, reason: "\(error)")
        }
    }

    public func currentOrPaused() -> RecordingState {
        (try? read()) ?? .unreadable
    }

    @discardableResult
    public func update(_ change: (inout RecordingState) -> Void) throws -> RecordingState {
        var state = try read()
        change(&state)
        try write(state)
        return state
    }

    public func write(_ state: RecordingState) throws {
        try FileManager.default.createDirectory(
            at: dataDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
    }

    public func observe(
        every interval: TimeInterval = 0.5,
        onChange: @escaping @Sendable (RecordingState) -> Void
    ) -> RecordingObservation {
        let timer = DispatchSource.makeTimerSource(
            queue: DispatchQueue(label: "io.github.harsha0912.recall.control")
        )
        var lastStamp = fileStamp()
        let observation = RecordingObservation(timer: timer, initial: try? read())
        let latest = observation.latest
        timer.schedule(
            deadline: .now() + interval,
            repeating: interval,
            leeway: .milliseconds(Int(interval * 500))
        )
        timer.setEventHandler {
            let stamp = fileStamp()
            let previous = latest.withLock { value in
                defer { value.retry = false }
                return value
            }
            guard stamp == nil || stamp != lastStamp || previous.state == nil || previous.retry
            else { return }
            lastStamp = stamp
            let now = try? read()
            latest.withLock { $0.state = now }
            if now != previous.state || previous.retry {
                onChange(now ?? .unreadable)
            }
        }
        timer.resume()
        return observation
    }

    private func controlIsMissing() -> Bool {
        var info = stat()
        guard lstat(fileURL.path, &info) != 0, errno == ENOENT else { return false }
        var directory = dataDirectory
        while stat(directory.path, &info) != 0 {
            guard errno == ENOENT, lstat(directory.path, &info) != 0, errno == ENOENT else {
                return false
            }
            let parent = directory.deletingLastPathComponent()
            guard parent.path != directory.path else { return false }
            directory = parent
        }
        return true
    }

    func fileStamp() -> FileStamp? {
        var info = stat()
        guard stat(fileURL.path, &info) == 0 else {
            return errno == ENOENT && controlIsMissing() ? .missing : nil
        }
        return .present(
            modified: info.st_mtimespec.tv_sec,
            modifiedNanos: info.st_mtimespec.tv_nsec,
            changed: info.st_ctimespec.tv_sec,
            changedNanos: info.st_ctimespec.tv_nsec,
            inode: info.st_ino,
            size: info.st_size
        )
    }
}

enum FileStamp: Equatable {
    case missing
    case present(
        modified: Int,
        modifiedNanos: Int,
        changed: Int,
        changedNanos: Int,
        inode: UInt64,
        size: Int64
    )
}

public final class RecordingObservation: Sendable {
    private let timer: any DispatchSourceTimer

    package let initial: RecordingState
    fileprivate let latest: OSAllocatedUnfairLock<(state: RecordingState?, retry: Bool)>

    init(timer: any DispatchSourceTimer, initial: RecordingState?) {
        self.timer = timer
        self.initial = initial ?? .unreadable
        latest = OSAllocatedUnfairLock(initialState: (state: initial, retry: false))
    }

    func recheckIfDifferent(from state: RecordingState) {
        latest.withLock { value in
            if state != (value.state ?? .unreadable) {
                value.retry = true
            }
        }
    }

    public func cancel() {
        timer.cancel()
    }

    deinit {
        timer.cancel()
    }
}

public struct RecordingControlError: Error, Equatable, CustomStringConvertible {
    public var path: String
    public var reason: String

    public var description: String {
        "Cannot read \(path): \(reason) The Recall app stays paused until this is fixed. "
            + "Quit Recall from its menu. Make sure the file is an ordinary file you can open, "
            + "holding only {\"paused\": true, \"visualRecordEnabled\": false}. Then open Recall "
            + "again and choose your switches before you resume. "
            + "Do not delete it, because it holds your recording switches."
    }
}
