import Foundation

public struct SimulationRequest: Equatable, Codable, Sendable {
    public var event: String
    public var requestedAt: Date

    public init(event: String, requestedAt: Date) {
        self.event = event
        self.requestedAt = requestedAt
    }
}
