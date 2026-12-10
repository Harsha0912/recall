import Foundation
import RecallCore

// The rows of the schema version 3 tables, as Swift values.
//
// `id` is nil for a value you are about to insert. The store's insert method
// returns a copy with the `id` the database gave it. `file` is a path
// relative to the data folder, as returned by `EncryptedFileStore.write`.

/// One encrypted audio file of one stream.
public struct AudioSegment: Equatable, Sendable {
    public var id: Int64?
    public var stream: AudioStream
    public var file: String
    public var startedAt: Date
    public var endedAt: Date
    /// Size of the encrypted file on disk.
    public var bytes: Int

    public init(
        id: Int64? = nil,
        stream: AudioStream,
        file: String,
        startedAt: Date,
        endedAt: Date,
        bytes: Int
    ) {
        self.id = id
        self.stream = stream
        self.file = file
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.bytes = bytes
    }
}

/// One stretch of speech, with absolute times (not relative to a chunk).
public struct TranscriptRecord: Equatable, Sendable {
    public var id: Int64?
    /// The audio file it came from. Nil once that file is deleted.
    public var audioSegmentID: Int64?
    public var stream: AudioStream
    public var startedAt: Date
    public var endedAt: Date
    /// A speaker label such as "me" or "speaker 2". Nil when unknown.
    public var speaker: String?
    public var text: String

    public init(
        id: Int64? = nil,
        audioSegmentID: Int64? = nil,
        stream: AudioStream,
        startedAt: Date,
        endedAt: Date,
        speaker: String? = nil,
        text: String
    ) {
        self.id = id
        self.audioSegmentID = audioSegmentID
        self.stream = stream
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.speaker = speaker
        self.text = text
    }
}

/// One encrypted video file of one display.
public struct VideoSegment: Equatable, Sendable {
    public var id: Int64?
    /// The display it shows (a `CGDirectDisplayID`).
    public var displayID: UInt32
    public var file: String
    public var startedAt: Date
    public var endedAt: Date
    public var bytes: Int
    public var width: Int
    public var height: Int

    public init(
        id: Int64? = nil,
        displayID: UInt32,
        file: String,
        startedAt: Date,
        endedAt: Date,
        bytes: Int,
        width: Int,
        height: Int
    ) {
        self.id = id
        self.displayID = displayID
        self.file = file
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.bytes = bytes
        self.width = width
        self.height = height
    }
}

/// One kept frame: which video segment holds it, and where.
public struct FrameRecord: Equatable, Sendable {
    public var id: Int64?
    public var capturedAt: Date
    public var displayID: UInt32
    public var videoSegmentID: Int64
    /// Milliseconds from the start of the video segment.
    public var offsetMilliseconds: Int
    /// The `moments` row on screen at that time (see `MomentStore.rowID(atOrBefore:)`).
    public var momentRowID: Int64?

    public init(
        id: Int64? = nil,
        capturedAt: Date,
        displayID: UInt32,
        videoSegmentID: Int64,
        offsetMilliseconds: Int,
        momentRowID: Int64? = nil
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.displayID = displayID
        self.videoSegmentID = videoSegmentID
        self.offsetMilliseconds = offsetMilliseconds
        self.momentRowID = momentRowID
    }
}

/// One transcript search result, with a few words around the match.
public struct TranscriptHit: Equatable, Sendable {
    public var record: TranscriptRecord
    /// Matching words sit between `MomentStore.highlightStart` and `highlightEnd`.
    public var snippet: String

    public init(record: TranscriptRecord, snippet: String) {
        self.record = record
        self.snippet = snippet
    }
}
