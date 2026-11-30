import Foundation

/// How long a connection may take, in two parts.
///
/// `read` drops a client that never finishes sending its request, so a
/// stuck or hostile program cannot hold connections open. `handler` starts
/// once the request is in and is much longer: the first search after launch
/// may wait for the embedding model to load.
struct HTTPTimeouts: Sendable {
    var read: TimeInterval
    var handler: TimeInterval

    static let standard = HTTPTimeouts(read: 10, handler: 120)
}
