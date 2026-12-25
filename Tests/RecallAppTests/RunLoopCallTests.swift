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

@MainActor
private func runMainLoop(until flag: Flag) {
    let ticks = Timer(timeInterval: 0.01, repeats: true) { _ in }
    RunLoop.main.add(ticks, forMode: .common)
    defer { ticks.invalidate() }
    let deadline = Date().addingTimeInterval(30)
    while !flag.isSet, Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
}

@MainActor
@Test func aQuitAskedInTheSameTurnAsAMessageRunsWhileTheMessageIsOpen() {
    let quit = Flag()
    let quitBehindMessage = Flag()
    let closed = Flag()

    RunLoopCall.soon {
        runMainLoop(until: quit)
        if quit.isSet { quitBehindMessage.mark() }
        closed.mark()
    }
    RunLoopCall.quit { quit.mark() }
    runMainLoop(until: closed)

    #expect(quitBehindMessage.isSet)
}

@MainActor
@Test func aMessageBehindAQuitWaitsUntilTheQuitIsOver() {
    var order: [String] = []
    let later = Flag()
    let message = Flag()

    RunLoopCall.soon { order.append("nothing to say") }
    RunLoopCall.quit {
        order.append("quit")
        RunLoopCall.soon {
            order.append("nothing to say, during the quit")
            later.mark()
        }
        runMainLoop(until: later)
        order.append("quit over")
    }
    RunLoopCall.soon {
        order.append("message")
        message.mark()
    }
    runMainLoop(until: message)

    #expect(
        order == [
            "nothing to say", "quit", "nothing to say, during the quit", "quit over", "message",
        ]
    )
}

@MainActor
@Test func onlyTheQuitPassesAnOpenMessageAndEverythingRunsOnce() {
    var order: [String] = []
    let quit = Flag()
    let last = Flag()

    RunLoopCall.soon {
        order.append("first message")
        runMainLoop(until: quit)
        order.append("first message closed")
    }
    RunLoopCall.soon { order.append("second message") }
    RunLoopCall.quit {
        order.append("quit")
        quit.mark()
    }
    RunLoopCall.soon {
        order.append("last")
        RunLoopCall.soon { last.mark() }
    }
    runMainLoop(until: last)

    #expect(order == ["first message", "quit", "first message closed", "second message", "last"])
}

@MainActor
@Test(arguments: [true, false])
func aSecondQuitWaitsForTheFirst(firstPassesMessages: Bool) {
    var order: [String] = []
    let later = Flag()
    let last = Flag()

    RunLoopCall.soon { order.append("nothing to say") }
    RunLoopCall.quit(passesMessages: firstPassesMessages) {
        order.append("quit")
        RunLoopCall.soon { RunLoopCall.soon { later.mark() } }
        runMainLoop(until: later)
        order.append("quit over")
    }
    RunLoopCall.quit {
        order.append("second quit")
        last.mark()
    }
    runMainLoop(until: last)

    #expect(order == ["nothing to say", "quit", "quit over", "second quit"])
}

@MainActor
@Test func aQuitPassesAMessageAlsoAfterAnEarlierQuitWasCalledOff() {
    var order: [String] = []
    let calledOff = Flag()
    let quit = Flag()
    let closed = Flag()

    RunLoopCall.quit {
        order.append("called off")
        calledOff.mark()
    }
    runMainLoop(until: calledOff)
    RunLoopCall.soon {
        order.append("message")
        runMainLoop(until: quit)
        order.append("closed")
        closed.mark()
    }
    RunLoopCall.quit {
        order.append("quit")
        quit.mark()
    }
    runMainLoop(until: closed)

    #expect(order == ["called off", "message", "quit", "closed"])
}

@MainActor
@Test func anUpdateThatAsksToQuitWaitsUntilTheMessageIsClosed() {
    var order: [String] = []
    let later = Flag()
    let updated = Flag()

    RunLoopCall.soon {
        order.append("message")
        RunLoopCall.soon { RunLoopCall.soon { later.mark() } }
        runMainLoop(until: later)
        order.append("closed")
    }
    RunLoopCall.quit(passesMessages: false) {
        order.append("update")
        updated.mark()
    }
    runMainLoop(until: updated)

    #expect(order == ["message", "closed", "update"])
}
