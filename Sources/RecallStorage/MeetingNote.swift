import Foundation

public struct MeetingNote: Equatable, Sendable, Identifiable {
    public struct Source: Codable, Equatable, Sendable {
        public var recordID: Int64?
        public var time: Date
        public var stream: String

        public init(recordID: Int64?, time: Date, stream: String) {
            self.recordID = recordID
            self.time = time
            self.stream = stream
        }
    }

    public struct Line: Codable, Equatable, Sendable {
        public var section: String
        public var text: String
        public var done: Bool
        public var source: Source?
        public var changed: Bool

        public init(
            section: String,
            text: String,
            done: Bool = false,
            source: Source? = nil,
            changed: Bool = false
        ) {
            self.section = section
            self.text = text
            self.done = done
            self.source = source
            self.changed = changed
        }

        public var isUnchangedQuote: Bool { source != nil && !changed }

        func isUnchangedQuote(before cutoff: Date) -> Bool {
            guard let source, !changed else { return false }
            return source.time < cutoff
        }
    }

    public struct Content: Codable, Equatable, Sendable {
        public var participants = ""
        public var notes = ""
        public var lines: [Line] = []
        public var usedInvite = false
        public var invitedNames = false
        public var edited = false
        public var filled = false
        public var microphoneOnly = false
        public var soundLost = false
        public var incomplete = false
        public var noticed: Date?

        public init() {}

        func isEmpty(title: String) -> Bool {
            ([title, participants, notes] + lines.map(\.text))
                .allSatisfy { $0.allSatisfy(\.isWhitespace) }
        }
    }

    public var id: String
    public var app: String
    public var start: Date
    public var end: Date
    public var createdAt: Date
    public var editedAt: Date
    public var title: String
    public var content: Content

    public init(
        id: String = UUID().uuidString,
        app: String,
        start: Date,
        end: Date,
        createdAt: Date,
        editedAt: Date,
        title: String = "",
        content: Content = Content()
    ) {
        self.id = id
        self.app = app
        self.start = start
        self.end = end
        self.createdAt = createdAt
        self.editedAt = editedAt
        self.title = title
        self.content = content
    }
}

public struct MeetingNoteHeading: Equatable, Sendable, Identifiable {
    public var id: String
    public var app: String
    public var start: Date
    public var title: String

    public init(id: String, app: String, start: Date, title: String) {
        self.id = id
        self.app = app
        self.start = start
        self.title = title
    }
}
