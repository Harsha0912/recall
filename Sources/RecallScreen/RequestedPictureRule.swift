import CoreGraphics

struct RequestedPictureRule: Sendable {
    private let isAllowed: Bool
    private let place: CGRect
    private var isWaiting = false

    init(steady: Bool, childWindows: Bool, place: CGRect) {
        isAllowed = !steady && !childWindows
        self.place = place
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
