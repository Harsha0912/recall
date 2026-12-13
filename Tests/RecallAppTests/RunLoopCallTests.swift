import Foundation
import Testing

@testable import RecallApp

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var set = false

    var isSet: Bool { lock.withLock { set } }

    func mark() { lock.withLock { set = true } }
}

@MainActor
@Test func aRunLoopCallIsMadeByTheRunLoopAndNotInsideTheCaller() {
    let called = Flag()

    RunLoopCall.soon { called.mark() }
    #expect(!called.isSet)

    let deadline = Date().addingTimeInterval(5)
    while !called.isSet, Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }

    #expect(called.isSet)
}
