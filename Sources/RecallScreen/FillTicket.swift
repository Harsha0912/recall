import Foundation
import RecallCore

public struct FillTicket: Equatable, Sendable {
    public static let lifetime: Duration = .milliseconds(150)

    let issuer: UUID
    let change: Int
    let displayID: UInt32
    let filter: FilterInEffect
    let windows: [OnScreenWindow]
    let front: FrontWindowStamp
    let visibility: CaptureVisibility
    public let requestedAt: ContinuousClock.Instant
    var ownWindow: UUID?
    var sight = Sight.something
    var wanted: WantedFilter.Check?

    func refusal(
        issuer: UUID,
        change: Int,
        displayID: UInt32,
        admitted: CaptureGate.Admitted,
        front: FrontWindowStamp,
        at now: ContinuousClock.Instant
    ) -> FrameDrop? {
        guard issuer == self.issuer, change == self.change, displayID == self.displayID,
            admitted.filter == filter, now - requestedAt <= Self.lifetime
        else { return .filterChanging }
        guard admitted.windows == windows else { return .unjudgedWindow }
        guard front == self.front else { return .frontChanged }
        return nil
    }
}
