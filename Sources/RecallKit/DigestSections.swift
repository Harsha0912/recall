/// The parts of one day's digest, already written in plain words.
///
/// The model fills these in. `DigestMarkdown` turns them into the file, so
/// the layout stays the same every night no matter what the model says.
public struct DigestSections: Equatable, Sendable {
    /// The day the digest covers, written as `YYYY-MM-DD`.
    public var day: String
    /// A few sentences about the day as a whole.
    public var summary: String
    /// What was done on each project, in the order to show them.
    public var projects: [Project]
    /// One line per conversation, such as a call or a meeting.
    public var conversations: [String]
    /// Things started but not finished, or promised to someone.
    public var openLoops: [String]

    public init(
        day: String,
        summary: String,
        projects: [Project] = [],
        conversations: [String] = [],
        openLoops: [String] = []
    ) {
        self.day = day
        self.summary = summary
        self.projects = projects
        self.conversations = conversations
        self.openLoops = openLoops
    }

    /// One project and the things done on it that day.
    public struct Project: Equatable, Sendable {
        public var name: String
        public var notes: [String]

        public init(name: String, notes: [String]) {
            self.name = name
            self.notes = notes
        }
    }
}
