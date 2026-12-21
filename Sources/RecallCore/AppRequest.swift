import Foundation

public struct AppRequest: Equatable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case serverOn = "server-on"
        case serverOff = "server-off"
        case quit
    }

    public static let lifetime: TimeInterval = 60

    public var kind: Kind
    public var requestedAt: Date
    public var launchID: UUID?

    public init(kind: Kind, requestedAt: Date, launchID: UUID? = nil) {
        self.kind = kind
        self.requestedAt = requestedAt
        self.launchID = launchID
    }
}

public struct UpdateStopRequest: Equatable, Codable, Sendable {
    public enum Role: String, Codable, Sendable { case forward, rollback }

    public static let lifetime: TimeInterval = 15

    public var launchID: UUID
    public var requestedAt: Date
    public var role: Role?
    public var enrollment: String?

    public init(launchID: UUID, requestedAt: Date, role: Role?, enrollment: String?) {
        self.launchID = launchID
        self.requestedAt = requestedAt
        self.role = role
        self.enrollment = enrollment
    }
}

public struct UpdateNowRequest: Equatable, Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        case check
        case install
        case cancel
    }

    public static let lifetime: TimeInterval = 15

    public var action: Action
    public var requestedAt: Date
    public var launchID: UUID
    public var historyBefore: Date?

    public init(action: Action, requestedAt: Date, launchID: UUID, historyBefore: Date? = nil) {
        self.action = action
        self.requestedAt = requestedAt
        self.launchID = launchID
        self.historyBefore = historyBefore
    }
}

public struct UpdateNowInbox: Equatable, Sendable {
    private var handled: Date?

    public init(alreadyThere request: UpdateNowRequest?) {
        handled = request?.requestedAt
    }

    public mutating func take(
        _ request: UpdateNowRequest?,
        now: Date,
        launch: UUID
    ) -> UpdateNowRequest? {
        guard let request, request.requestedAt != handled else { return nil }
        handled = request.requestedAt
        let age = now.timeIntervalSince(request.requestedAt)
        guard age >= -UpdateNowRequest.lifetime, age <= UpdateNowRequest.lifetime,
            request.launchID == launch
        else { return nil }
        return request
    }
}

public struct AppRequestInbox: Equatable, Sendable {
    private var handled: Date?

    public init(alreadyThere request: AppRequest?) {
        handled = request?.requestedAt
    }

    public mutating func take(
        _ request: AppRequest?,
        now: Date,
        launch: UUID? = nil
    ) -> AppRequest? {
        guard let request, request.requestedAt != handled else { return nil }
        handled = request.requestedAt
        let age = now.timeIntervalSince(request.requestedAt)
        guard age >= -AppRequest.lifetime, age <= AppRequest.lifetime else { return nil }
        guard request.launchID == nil || request.launchID == launch else { return nil }
        return request
    }
}
