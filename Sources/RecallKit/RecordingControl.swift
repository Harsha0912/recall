import Foundation
import RecallCore

/// The one shared copy of the on and off switches, kept in
/// `<data folder>/control.json` (0600).
///
/// The app, `recall pause` and the local server all change the same file,
/// and the app notices a change within about a second through `observe`.
///
///     let control = RecordingControl(dataDirectory: folder)
///     try control.update { $0.paused = true }
///     let watch = control.observe { state in ... }
public struct RecordingControl: Sendable {
    public static let fileName = "control.json"

    public let dataDirectory: URL

    public init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

    public var fileURL: URL {
        dataDirectory.appendingPathComponent(Self.fileName)
    }

    /// The saved switches. No file means the defaults (recording, call mode
    /// off, visual record on). A file that is not valid JSON throws.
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

    /// The saved switches, or `RecordingState.unreadable` (paused) when the
    /// file is broken. Recorders use this so a broken file stops recording.
    public func currentOrPaused() -> RecordingState {
        (try? read()) ?? .unreadable
    }

    /// Changes the switches and saves them. Returns the new state.
    ///
    /// Two programs changing the file in the same millisecond could lose
    /// one change. People flip these by hand, so we accept that instead of
    /// adding file locks.
    @discardableResult
    public func update(_ change: (inout RecordingState) -> Void) throws -> RecordingState {
        var state = try read()
        change(&state)
        try write(state)
        return state
    }

    /// Saves `state`, replacing the file in one step so a reader never sees
    /// half a file. Creates the data folder (0700) if needed.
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

    /// Calls `onChange` from a background queue whenever the saved switches
    /// change, checking every `interval` seconds. It does not call it for the
    /// state at the time you start; read that yourself first.
    ///
    /// Checking a tiny file twice a second costs nothing measurable. A file
    /// system watcher would lose track of the file whenever it is replaced,
    /// which is how `write` saves it. Keep the returned value; the checks
    /// stop when you call `cancel()` on it or it goes away.
    public func observe(
        every interval: TimeInterval = 0.5,
        onChange: @escaping @Sendable (RecordingState) -> Void
    ) -> RecordingObservation {
        let timer = DispatchSource.makeTimerSource(
            queue: DispatchQueue(label: "io.github.harsha0912.recall.control")
        )
        var last = currentOrPaused()
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler {
            let now = currentOrPaused()
            if now != last {
                last = now
                onChange(now)
            }
        }
        timer.resume()
        return RecordingObservation(timer: timer)
    }
}

/// A running `RecordingControl.observe`. The checks stop on `cancel()` or
/// when this goes away.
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

/// `control.json` exists but could not be read. The message names the file.
public struct RecordingControlError: Error, Equatable, CustomStringConvertible {
    public var path: String
    public var reason: String

    public var description: String {
        "Cannot read \(path): \(reason) Delete the file to go back to the defaults."
    }
}
