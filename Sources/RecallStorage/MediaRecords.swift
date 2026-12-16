import Foundation
import RecallCore

public struct AudioSegment: Codable, Equatable, Sendable {
    public struct Identity: Hashable, Sendable {
        public let id: Int64
        public let file: String
    }

    public var identity: Identity? {
        id.map { Identity(id: $0, file: file) }
    }

    public var id: Int64?
    public var stream: AudioStream
    public var file: String
    public var startedAt: Date
    public var endedAt: Date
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

public struct TranscriptRecord: Equatable, Sendable {
    public var id: Int64?
    public var audioSegmentID: Int64?
    public var stream: AudioStream
    public var startedAt: Date
    public var endedAt: Date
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

public struct VideoSegment: Codable, Equatable, Sendable {
    public var id: Int64?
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

public struct FrameRecord: Equatable, Sendable {
    public var id: Int64?
    public var capturedAt: Date
    public var displayID: UInt32
    public var videoSegmentID: Int64
    public var offsetMilliseconds: Int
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

public struct TranscriptHit: Equatable, Sendable {
    public var record: TranscriptRecord
    public var snippet: String

    public init(record: TranscriptRecord, snippet: String) {
        self.record = record
        self.snippet = snippet
    }
}
