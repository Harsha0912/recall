import CoreGraphics
import Foundation
import ScreenCaptureKit

struct RequestedPictureRule: Sendable {
    private let isAllowed: Bool
    private let place: CGRect
    private var isWaiting = false

    init(steady: Bool, childWindows: Bool, place: CGRect) {
        isAllowed = !steady && !childWindows
        self.place = place
    }

    init(
        settings: FrameSourceSettings,
        snapshots: SCStreamConfiguration,
        startedAt place: CGRect
    ) {
        var childWindows = true
        if #available(macOS 14.2, *) { childWindows = snapshots.includeChildWindows }
        self.init(
            steady: settings.trial.steadySampling,
            childWindows: childWindows,
            place: place
        )
    }

    mutating func begins(isDelivering: Bool, at current: CGRect) -> Bool {
        guard isAllowed, isDelivering, !isWaiting, current == place else { return false }
        isWaiting = true
        return true
    }

    mutating func mayDeliver(at current: CGRect) -> Bool {
        isWaiting = false
        return current == place
    }
}

final class RequestedPictures: @unchecked Sendable {
    typealias Arrival = @Sendable (ScreenFrame?) -> Void

    private let lock = NSLock()
    private var rule: RequestedPictureRule
    private let place: @Sendable () -> CGRect

    init(_ rule: RequestedPictureRule, place: @escaping @Sendable () -> CGRect) {
        self.rule = rule
        self.place = place
    }

    func ask(
        isDelivering: Bool,
        take: (@escaping Arrival) -> Void,
        send: @escaping @Sendable (ScreenFrame) -> Void
    ) -> Bool {
        let current = place()
        guard lock.withLock({ rule.begins(isDelivering: isDelivering, at: current) }) else {
            return false
        }
        take { [self] frame in
            let current = place()
            guard lock.withLock({ rule.mayDeliver(at: current) }), var frame,
                DisplayStream.snapshotFailure(frame) == nil
            else { return }
            frame.heldAt = .now
            send(frame)
        }
        return true
    }
}
