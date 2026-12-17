import Foundation
import RecallCore

public enum EmbeddedKind: String, Sendable, CaseIterable {
    case moment
    case transcript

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

public struct PendingMoment: Equatable, Sendable {
    public var rowID: Int64
    public var moment: Moment
    package var chromeGeneration: Int64?
}

public struct PendingTranscript: Equatable, Sendable {
    public var record: TranscriptRecord
}

public struct PendingWatermark: Equatable, Sendable {
    public var generation: Int64
    public var momentRowID: Int64
    public var transcriptID: Int64

    public init(generation: Int64, momentRowID: Int64, transcriptID: Int64) {
        self.generation = generation
        self.momentRowID = momentRowID
        self.transcriptID = transcriptID
    }
}

public struct StoredVector: Equatable, Sendable {
    public var ownerID: Int64
    public var chunk: Int
    public var vector: [Float]
}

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

public struct VectorFilter: Equatable, Sendable {
    public var app: String?
    public var speaker: String?
    public var since: Date?
    public var until: Date?

    public init(app: String? = nil, speaker: String? = nil, since: Date? = nil, until: Date? = nil)
    {
        self.app = app
        self.speaker = speaker
        self.since = since
        self.until = until
    }
}
