import Foundation

enum RunLoopCall {
    static func soon(on runLoop: RunLoop = .main, _ work: @escaping @Sendable () -> Void) {
        runLoop.perform(inModes: [.common], block: work)
        CFRunLoopWakeUp(runLoop.getCFRunLoop())
    }
}
