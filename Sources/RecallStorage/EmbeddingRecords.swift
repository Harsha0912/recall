import Foundation
import RecallCore

// The values `EmbeddingStore` reads and writes.

/// The two kinds of saved text that get vectors.
public enum EmbeddedKind: String, Sendable, CaseIterable {
    case moment
    case transcript

    /// The vector table for this kind, and its column that points at the row.
    var table: String {
        switch self {
        case .moment: "moment_embeddings"
        case .transcript: "transcript_embeddings"
        }
    }

    var ownerColumn: String {
        switch self {
        case .moment: "moment_rowid"
        case .transcript: "transcript_id"
        }
    }
}

/// A moment with no vectors yet for the current model.
public struct PendingMoment: Equatable, Sendable {
    /// The moment's integer `rowid`, which its vectors point at.
    public var rowID: Int64
    public var moment: Moment
}

/// A transcript segment with no vectors yet for the current model.
public struct PendingTranscript: Equatable, Sendable {
    public var record: TranscriptRecord
}

/// One saved vector: which row it belongs to and which chunk of that row.
public struct StoredVector: Equatable, Sendable {
    /// A moment's `rowid` or a transcript segment's `id`.
    public var ownerID: Int64
    public var chunk: Int
    public var vector: [Float]
}

/// How much of the history has vectors, for `recall index status`.
public struct EmbeddingCounts: Equatable, Sendable {
    public var indexedMoments = 0
    public var pendingMoments = 0
    public var indexedTranscripts = 0
    public var pendingTranscripts = 0
    public var failedMoments = 0
    public var failedTranscripts = 0

    public init() {}

    public var pendingTotal: Int { pendingMoments + pendingTranscripts }
    public var failedTotal: Int { failedMoments + failedTranscripts }
}

/// Which rows a vector search looks at. Nil means "no limit".
public struct VectorFilter: Equatable, Sendable {
    /// Moments only: an app name or bundle ID.
    public var app: String?
    /// Transcripts only: a speaker label, ignoring case.
    public var speaker: String?
    /// At or after this time.
    public var since: Date?
    /// Before this time.
    public var until: Date?

    public init(app: String? = nil, speaker: String? = nil, since: Date? = nil, until: Date? = nil)
    {
        self.app = app
        self.speaker = speaker
        self.since = since
        self.until = until
    }
}
