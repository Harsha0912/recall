public struct DigestSections: Equatable, Sendable {
    public var day: String
    public var summary: String
    public var projects: [Project]
    public var conversations: [String]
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

    public struct Project: Equatable, Sendable {
        public var name: String
        public var notes: [String]

        public init(name: String, notes: [String]) {
            self.name = name
            self.notes = notes
        }
    }
}
