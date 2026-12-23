import Foundation
import RecallProcessTestSupport
import Testing

@testable import RecallApp

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var set = false

    var isSet: Bool { lock.withLock { set } }

    func mark() { lock.withLock { set = true } }
}

@MainActor
@Test func aRunLoopCallIsMadeByTheRunLoopAndNotInsideTheCaller() throws {
    let called = Flag()

    RunLoopCall.soon { called.mark() }
    #expect(!called.isSet)

    try waitOnThisThread("the run loop to make the call") {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        return called.isSet
    }
}
