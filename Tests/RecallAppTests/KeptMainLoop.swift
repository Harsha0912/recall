import Foundation
import Testing

@MainActor
enum KeptMainLoop {
    private(set) static var isKept = false
    private(set) static var stops = 0

    private static let start: Void = {
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { isKept = true }
            while true {
                let result = autoreleasepool { CFRunLoopRunInMode(.defaultMode, 1_000_000, true) }
                switch result {
                case .stopped: MainActor.assumeIsolated { stops += 1 }
                case .finished: Thread.sleep(forTimeInterval: 0.001)
                default: break
                }
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }()

    static func keep() { _ = start }
}

@MainActor
@Test func aStoppedMainLoopDoesNotEndTheTests() async throws {
    KeptMainLoop.keep()
    for _ in 0..<12_000 where !KeptMainLoop.isKept {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(KeptMainLoop.isKept)
    let before = KeptMainLoop.stops
    CFRunLoopStop(CFRunLoopGetMain())
    for _ in 0..<12_000 where KeptMainLoop.stops == before {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(KeptMainLoop.stops > before)
}
