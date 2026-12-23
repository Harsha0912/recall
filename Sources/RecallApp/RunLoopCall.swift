import Foundation

enum RunLoopCall {
    static func soon(on runLoop: RunLoop = .main, _ work: @escaping @Sendable () -> Void) {
        runLoop.perform(inModes: [.common], block: work)
        CFRunLoopWakeUp(runLoop.getCFRunLoop())
    }

    @MainActor
    static func answer<Answer: Sendable>(
        _ question: @escaping @MainActor () -> Answer
    ) async -> Answer {
        await withCheckedContinuation { continuation in
            soon { MainActor.assumeIsolated { continuation.resume(returning: question()) } }
        }
    }
}
