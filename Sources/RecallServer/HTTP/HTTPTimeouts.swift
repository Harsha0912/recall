import Foundation

struct HTTPTimeouts: Sendable {
    var read: TimeInterval
    var handler: TimeInterval

    static let standard = HTTPTimeouts(read: 10, handler: 120)
}
