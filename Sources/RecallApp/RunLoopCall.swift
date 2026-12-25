import Foundation

@MainActor
enum RunLoopCall {
    @MainActor
    private final class Quit {
        let work: @MainActor () -> Void
        var hasRun = false

        init(_ work: @escaping @MainActor () -> Void) { self.work = work }
    }

    private static var waitingQuits: [Quit] = []
    private static var isQuitRunning = false

    static func soon(_ work: @escaping @MainActor () -> Void) {
        perform {
            waitingQuits.forEach { quit in perform { if !isQuitRunning { run(quit) } } }
            work()
        }
    }

    static func answer<Answer: Sendable>(
        _ question: @escaping @MainActor () -> Answer
    ) async -> Answer {
        await withCheckedContinuation { continuation in
            soon { continuation.resume(returning: question()) }
        }
    }

    static func quit(
        passesMessages: Bool = true,
        _ work: @escaping @MainActor () -> Void
    ) {
        let quit = Quit(work)
        if passesMessages { waitingQuits.append(quit) }
        perform { run(quit) }
    }

    private static func run(_ quit: Quit) {
        guard !quit.hasRun else { return }
        quit.hasRun = true
        waitingQuits.removeAll { $0 === quit }
        let wasRunning = isQuitRunning
        isQuitRunning = true
        defer { isQuitRunning = wasRunning }
        quit.work()
    }

    private static func perform(_ work: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated(work) }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}
