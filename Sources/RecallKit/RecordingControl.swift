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
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return RecordingState()
        }
        do {
            return try JSONDecoder().decode(RecordingState.self, from: Data(contentsOf: fileURL))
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
        let retry = OSAllocatedUnfairLock(initialState: false)
        let (initial, poll) = Self.makePoll(read: read, stamp: fileStamp, retry: retry)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler {
            if let change = poll() {
                onChange(change)
            }
        }
        timer.resume()
        return RecordingObservation(timer: timer, initial: initial, retry: retry)
    }

    static func makePoll(
        read: @escaping () throws -> RecordingState,
        stamp: @escaping () -> String?,
        retry: OSAllocatedUnfairLock<Bool> = OSAllocatedUnfairLock(initialState: false)
    ) -> (initial: RecordingState, poll: () -> RecordingState?) {
        let initial = try? read()
        var last = initial
        var lastStamp: String?
        let poll: () -> RecordingState? = {
            let forceDelivery = retry.withLock { pending in
                defer { pending = false }
                return pending
            }
            let currentStamp = stamp()
            if !forceDelivery, let currentStamp, currentStamp == lastStamp { return nil }
            let state = try? read()
            lastStamp = state == nil ? nil : currentStamp
            guard state != last || (forceDelivery && state != nil) else { return nil }
            last = state
            return state ?? .unreadable
        }
        return (initial ?? .unreadable, poll)
    }

    func fileStamp() -> String? {
        var info = stat()
        guard stat(fileURL.path, &info) == 0 else { return nil }
        let changed = info.st_mtimespec
        return "\(changed.tv_sec).\(changed.tv_nsec) \(info.st_ino) \(info.st_size)"
    }
}

public final class RecordingObservation: Sendable {
    private let timer: any DispatchSourceTimer
    private let retry: OSAllocatedUnfairLock<Bool>
    let initial: RecordingState

    init(
        timer: any DispatchSourceTimer,
        initial: RecordingState,
        retry: OSAllocatedUnfairLock<Bool>
    ) {
        self.retry = retry
        self.timer = timer
        self.initial = initial
    }

    func requestRetry() {
        retry.withLock { $0 = true }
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
        "Cannot read \(path): \(reason) Delete the file to go back to the defaults."
    }
}
