import Foundation

struct HTTPTimeouts: Sendable {
    var read: TimeInterval
    var handler: TimeInterval
    var send: TimeInterval = 120

    static let standard = HTTPTimeouts(read: 10, handler: 120)
}
