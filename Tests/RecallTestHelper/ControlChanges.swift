import Foundation
import RecallCore
import RecallKit
import RecallStorage

func changeOften(
    in folder: URL,
    _ field: WritableKeyPath<RecordingState, Bool>,
    stopsAt stop: Bool
) -> String {
    let control = RecordingControl(dataDirectory: folder)
    var lost = 0
    var refusedStops = 0
    var stuckStarts = 0
    for round in 0..<100 {
        let wanted = round.isMultiple(of: 2) ? stop : !stop
        let tries = wanted == stop ? 1 : 2_000
        let saved = (0..<tries).contains { _ in
            (try? control.update(waitingUpTo: 500) { $0[keyPath: field] = wanted }) != nil
        }
        guard saved else {
            if wanted == stop { refusedStops += 1 } else { stuckStarts += 1 }
            continue
        }
        usleep(UInt32.random(in: 0...300))
        if control.currentOrPaused()[keyPath: field] != wanted { lost += 1 }
    }
    return "lost \(lost), refused stops \(refusedStops), stuck starts \(stuckStarts)"
}

func holdControlLock(in folder: URL) throws {
    try ProcessLock.withControlLock(in: folder, timeout: 5) {
        FileManager.default.createFile(
            atPath: folder.appendingPathComponent("held").path,
            contents: nil
        )
        Thread.sleep(forTimeInterval: 900)
    }
}
