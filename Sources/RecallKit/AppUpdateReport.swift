import Foundation

public struct AppUpdateReport: Codable, Equatable, Sendable {
    public static let requestsVersion = 1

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
        public var signed: Bool?
        public var schema: Int?
        public var history: Bool?
        public var historyBefore: Date?

        public init(signed: Bool?, schema: Int?, history: Bool?, historyBefore: Date?) {
            self.signed = signed
            self.schema = schema
            self.history = history
            self.historyBefore = historyBefore
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            signed = try? container.decodeIfPresent(Bool.self, forKey: .signed)
            schema = try? container.decodeIfPresent(Int.self, forKey: .schema)
            history = try? container.decodeIfPresent(Bool.self, forKey: .history)
            historyBefore = try? container.decodeIfPresent(Date.self, forKey: .historyBefore)
        }

        public var isComplete: Bool {
            signed == true && schema != nil && history != nil && historyBefore != nil
        }

        private enum CodingKeys: String, CodingKey {
            case signed, schema, history, historyBefore
        }
    }

    public struct Answer: Codable, Equatable, Sendable {
        public enum Outcome: String, Codable, Sendable {
            case checked
            case started
            case joined
            case canceled
            case tooLate = "too-late"
            case idle
            case held
            case refused
            case unknown
        }

        public var request: UUID
        public var outcome: Outcome
        public var at: Date
        public var session: UUID?
        public var running: Bool?
        public var line: String?
        public var readiness: Readiness?

        public init(
            request: UUID,
            outcome: Outcome,
            at: Date,
            session: UUID? = nil,
            running: Bool? = nil,
            line: String? = nil,
            readiness: Readiness? = nil
        ) {
            self.request = request
            self.outcome = outcome
            self.at = at
            self.session = session
            self.running = running
            self.line = line
            self.readiness = readiness
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            request = try container.decode(UUID.self, forKey: .request)
            at = try container.decode(Date.self, forKey: .at)
            outcome = (try? container.decode(Outcome.self, forKey: .outcome)) ?? .unknown
            session = try? container.decodeIfPresent(UUID.self, forKey: .session)
            running = try? container.decodeIfPresent(Bool.self, forKey: .running)
            line = try? container.decodeIfPresent(String.self, forKey: .line)
            readiness = try? container.decodeIfPresent(Readiness.self, forKey: .readiness)
        }

        private enum CodingKeys: String, CodingKey {
            case request, outcome, at, session, running, line, readiness
        }
    }

    private struct LossyAnswer: Decodable {
        let value: Answer?

        init(from decoder: Decoder) throws {
            value = try? Answer(from: decoder)
        }
    }

    public var phase: Phase
    public var line: String
    public var version: String?
    public var session: UUID?
    public var cancelable: Bool?
    public var requests: Int?
    public var answers: [Answer]?

    public init(
        phase: Phase,
        line: String,
        version: String? = nil,
        session: UUID? = nil,
        cancelable: Bool? = nil,
        requests: Int? = nil,
        answers: [Answer]? = nil
    ) {
        self.phase = phase
        self.line = line
        self.version = version
        self.session = session
        self.cancelable = cancelable
        self.requests = requests
        self.answers = answers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        phase = (try? container.decode(Phase.self, forKey: .phase)) ?? .unknown
        line = (try? container.decode(String.self, forKey: .line)) ?? ""
        version = try? container.decodeIfPresent(String.self, forKey: .version)
        session = try? container.decodeIfPresent(UUID.self, forKey: .session)
        cancelable = try? container.decodeIfPresent(Bool.self, forKey: .cancelable)
        requests = try? container.decodeIfPresent(Int.self, forKey: .requests)
        answers = (try? container.decodeIfPresent([LossyAnswer].self, forKey: .answers))?
            .map { $0.compactMap(\.value) }
    }

    public var isRunning: Bool {
        [.checking, .downloading, .waiting, .restarting].contains(phase)
    }

    public var takesRequests: Bool {
        (requests ?? 0) >= Self.requestsVersion
    }

    public func answer(to request: UUID) -> Answer? {
        answers?.last { $0.request == request }
    }

    private enum CodingKeys: String, CodingKey {
        case phase, line, version, session, cancelable, requests, answers
    }
}
