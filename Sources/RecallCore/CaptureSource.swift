/// Anything the menu bar app starts at launch and stops at quit: screen
/// text, audio, the visual record, and the local server.
///
/// `LiveSources` in RecallKit holds the list. It calls `start()` once, then
/// `apply(_:)` with the current switches and again every time they change,
/// and `stop()` at quit. Each source decides what the switches mean for it:
/// the audio recorder reads `callMode`, the frame recorder reads
/// `visualRecordEnabled`, and everyone stops capturing while `paused`.
///
/// Make your source an actor, or protect its state another way, because
/// these calls can come from different threads.
public protocol CaptureSource: AnyObject, Sendable {
    /// A short name for menus and logs, such as "Screen text".
    var name: String { get }

    /// Gets ready and starts capturing, unless the last `apply` paused it.
    /// Throwing marks only this source as failed; the others keep running.
    func start() async throws

    /// Stops capturing and finishes any file in progress. Called at quit.
    func stop() async

    /// Follows new switches. Called right after `start()` and on each change.
    func apply(_ state: RecordingState) async

    /// One line for `recall status` and the menu, such as "recording" or
    /// "paused". Never include captured text.
    func statusLine() async -> String

    /// Forgets anything captured but not yet saved, such as an audio chunk
    /// or a video segment still in memory, and keeps recording. Called by
    /// "delete the last N minutes", so the deleted minutes cannot be saved
    /// a moment later.
    func discardBuffered() async
}

extension CaptureSource {
    /// Most sources save as they go and hold nothing back.
    public func discardBuffered() async {}
}
