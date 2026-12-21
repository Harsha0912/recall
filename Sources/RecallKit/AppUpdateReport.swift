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

    public var phase: Phase
    public var line: String
    public var version: String?
    public var answered: Date?
    public var session: UUID?

    public init(
        phase: Phase,
        line: String,
        version: String? = nil,
        answered: Date? = nil,
        session: UUID? = nil
    ) {
        self.phase = phase
        self.line = line
        self.version = version
        self.answered = answered
        self.session = session
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        phase = (try? container.decode(Phase.self, forKey: .phase)) ?? .unknown
        line = (try? container.decode(String.self, forKey: .line)) ?? ""
        version = try? container.decodeIfPresent(String.self, forKey: .version)
        answered = try? container.decodeIfPresent(Date.self, forKey: .answered)
        session = try? container.decodeIfPresent(UUID.self, forKey: .session)
    }

    public var isRunning: Bool {
        [.checking, .downloading, .waiting, .restarting].contains(phase)
    }

    private enum CodingKeys: String, CodingKey {
        case phase, line, version, answered, session
    }
}
