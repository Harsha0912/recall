import Foundation
import RecallCore
import RecallStorage

func quitWhileSaving(in dataDirectory: URL, keyStore: any KeyStore) throws -> Never {
    for signalNumber in [SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGTRAP] {
        signal(signalNumber) { _exit(100 + $0) }
    }
    atexit {
        print("went on after the library")
        fflush(stdout)
    }
    guard DatabaseLibrary.endProcessBeforeItsShutdown() else { exit(3) }
    let database = try RecallDatabase.open(in: dataDirectory, keyStore: keyStore)
    let started = DispatchSemaphore(value: 0)
    for worker in 0..<4 {
        Thread.detachNewThread {
            var saved = 0
            while true {
                if worker < 2 {
                    let inserted: Void? = try? database.moments.insert(
                        Moment(
                            timestamp: Date(),
                            appName: "Helper",
                            bundleID: "helper",
                            windowTitle: "worker \(worker) row \(saved)",
                            url: nil,
                            text: String(repeating: "row \(saved) ", count: 400),
                            source: .accessibility
                        )
                    )
                    if inserted == nil { continue }
                } else {
                    _ = try? database.transcripts.pendingAudioSegments(stream: .mic, limit: 10)
                    _ = try? database.moments.count()
                }
                saved += 1
                if saved == 3 { started.signal() }
            }
        }
    }
    for _ in 0..<4 { started.wait() }
    exit(EXIT_SUCCESS)
}
