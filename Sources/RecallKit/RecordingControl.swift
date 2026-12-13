import Foundation
import RecallCore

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
        var last = currentOrPaused()
        var lastStamp = fileStamp()
        timer.schedule(
            deadline: .now() + interval,
            repeating: interval,
            leeway: .milliseconds(Int(interval * 500))
        )
        timer.setEventHandler {
            let stamp = fileStamp()
            guard stamp != lastStamp else { return }
            lastStamp = stamp
            let now = currentOrPaused()
            if now != last {
                last = now
                onChange(now)
            }
        }
        timer.resume()
        return RecordingObservation(timer: timer)
    }

    func fileStamp() -> String {
        var info = stat()
        guard stat(fileURL.path, &info) == 0 else { return "missing" }
        let changed = info.st_mtimespec
        return "\(changed.tv_sec).\(changed.tv_nsec) \(info.st_ino) \(info.st_size)"
    }
}

public final class RecordingObservation: Sendable {
    private let timer: any DispatchSourceTimer

    init(timer: any DispatchSourceTimer) {
        self.timer = timer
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
