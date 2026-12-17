import Foundation
import RecallKit
import RecallStorage

package struct VisualRecipient: Codable, Equatable, Sendable {
    package var client: String
    package var registration: UUID

    package static func current(registration: UUID, in dataDirectory: URL) -> VisualRecipient? {
        AIApp.registered(as: registration, in: dataDirectory).map {
            VisualRecipient(client: $0.rawValue, registration: registration)
        }
    }
}

package struct VisualApproval: Codable, Equatable, Sendable {
    package static let longestLifetime: TimeInterval = 600

    package var id: UUID
    package var recipient: VisualRecipient
    package var store: String
    package var user: UInt32
    package var frameID: Int64
    package var capturedAt: Date
    package var displayID: UInt32
    package var sha256: String
    package var approvedAt: Date
    package var expiresAt: Date

    package init(
        id: UUID = UUID(),
        still: VisualStill,
        recipient: VisualRecipient,
        dataDirectory: URL,
        approvedAt: Date,
        lifetime: TimeInterval = longestLifetime
    ) {
        self.id = id
        self.recipient = recipient
        store = Self.store(of: dataDirectory)
        user = Self.currentUser
        frameID = still.frameID
        capturedAt = still.capturedAt
        displayID = still.displayID
        sha256 = still.sha256
        self.approvedAt = approvedAt
        expiresAt = approvedAt.addingTimeInterval(min(lifetime, Self.longestLifetime))
    }

    package static func store(of dataDirectory: URL) -> String {
        MediaFolder.id(of: dataDirectory)
    }

    package static var currentUser: UInt32 { getuid() }

    func allows(_ wanted: VisualRecipient, store wantedStore: String, at time: Date) -> Bool {
        recipient == wanted && store == wantedStore && user == Self.currentUser
            && approvedAt <= time && time < expiresAt
            && expiresAt.timeIntervalSince(approvedAt) <= Self.longestLifetime
            && capturedAt <= approvedAt
    }
}

package protocol VisualApprovals: Sendable {
    func open(for recipient: VisualRecipient, from start: Date, through end: Date) throws
        -> [VisualApproval]
    func redeem(_ approvals: [VisualApproval], at time: Date) throws -> Bool
}

struct VisualSharing: Sendable {
    let registration: UUID
    let approvals: any VisualApprovals
    var now: @Sendable () -> Date = { Date() }
}
