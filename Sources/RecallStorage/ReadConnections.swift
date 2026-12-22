import Foundation

final class ReadConnections: @unchecked Sendable {
    static let limit = 4

    private let open: () throws -> Database
    private let condition = NSCondition()
    private var idle: [Database] = []
    private var opened = 0

    init(open: @escaping () throws -> Database) {
        self.open = open
    }

    func use<Result>(_ body: (Database) throws -> Result) throws -> Result {
        let connection = try take()
        defer { give(connection) }
        return try connection.locked { try body(connection) }
    }

    private func take() throws -> Database {
        condition.lock()
        while idle.isEmpty, opened >= Self.limit { condition.wait() }
        if let connection = idle.popLast() {
            condition.unlock()
            return connection
        }
        opened += 1
        condition.unlock()
        do {
            return try open()
        } catch {
            condition.lock()
            opened -= 1
            condition.signal()
            condition.unlock()
            throw error
        }
    }

    private func give(_ connection: Database) {
        condition.lock()
        idle.append(connection)
        condition.signal()
        condition.unlock()
    }
}

final class WritingThread: @unchecked Sendable {
    private let lock = NSLock()
    private var thread: pthread_t?

    var isCurrent: Bool {
        lock.withLock { thread.map { pthread_equal($0, pthread_self()) != 0 } ?? false }
    }

    func begin() { lock.withLock { thread = pthread_self() } }

    func end() { lock.withLock { thread = nil } }
}
