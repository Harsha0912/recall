import Foundation

public struct AppUpdateReport: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        case available
        case unavailable
        case checking
        case downloading
        case waiting
        case restarting
        case upToDate = "up-to-date"
        case canceled
        case stopped
        case attention
        case unknown
    }

    public struct Readiness: Codable, Equatable, Sendable {
        public var request: Date
        public var signed: Bool?
        public var schema: Int?
        public var history: Bool?
        public var historyBefore: Date?

        public init(
            request: Date,
            signed: Bool?,
            schema: Int?,
            history: Bool?,
            historyBefore: Date? = nil
        ) {
            self.request = request
            self.signed = signed
            self.schema = schema
            self.history = history
            self.historyBefore = historyBefore
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            request = try container.decode(Date.self, forKey: .request)
            signed = try? container.decodeIfPresent(Bool.self, forKey: .signed)
            schema = try? container.decodeIfPresent(Int.self, forKey: .schema)
            history = try? container.decodeIfPresent(Bool.self, forKey: .history)
            historyBefore = try? container.decodeIfPresent(Date.self, forKey: .historyBefore)
        }

        public var isComplete: Bool {
            signed == true && schema != nil && history != nil
        }

        private enum CodingKeys: String, CodingKey {
            case request, signed, schema, history, historyBefore
        }
    }

    public var phase: Phase
    public var line: String
    public var version: String?
    public var answered: Date?
    public var session: UUID?
    public var answers: [Date]?
    public var readiness: Readiness?
    public var cancelable: Bool?

    public init(
        phase: Phase,
        line: String,
        version: String? = nil,
        answered: Date? = nil,
        session: UUID? = nil,
        answers: [Date]? = nil,
        readiness: Readiness? = nil,
        cancelable: Bool? = nil
    ) {
        self.phase = phase
        self.line = line
        self.version = version
        self.answered = answered
        self.session = session
        self.answers = answers
        self.readiness = readiness
        self.cancelable = cancelable
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        phase = (try? container.decode(Phase.self, forKey: .phase)) ?? .unknown
        line = (try? container.decode(String.self, forKey: .line)) ?? ""
        version = try? container.decodeIfPresent(String.self, forKey: .version)
        answered = try? container.decodeIfPresent(Date.self, forKey: .answered)
        session = try? container.decodeIfPresent(UUID.self, forKey: .session)
        answers = try? container.decodeIfPresent([Date].self, forKey: .answers)
        readiness = try? container.decodeIfPresent(Readiness.self, forKey: .readiness)
        cancelable = try? container.decodeIfPresent(Bool.self, forKey: .cancelable)
    }

    public var isRunning: Bool {
        [.checking, .downloading, .waiting, .restarting].contains(phase)
    }

    public func acknowledges(_ request: Date) -> Bool {
        answered == request || answers?.contains(request) == true
    }

    private enum CodingKeys: String, CodingKey {
        case phase, line, version, answered, session, answers, readiness, cancelable
    }
}
