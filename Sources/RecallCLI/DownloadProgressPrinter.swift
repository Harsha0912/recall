import Foundation
import RecallAudio

final class DownloadProgressPrinter: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPercent: [String: Int] = [:]

    var report: ModelProgressHandler {
        { [self] model, fraction in show(model: model, fraction: fraction) }
    }

    private func show(model: String, fraction: Double) {
        let percent = Int((fraction * 100).rounded(.down))
        lock.lock()
        let isNew = lastPercent[model] != percent
        lastPercent[model] = percent
        lock.unlock()
        guard isNew else { return }
        let lineEnd = percent >= 100 ? "\n" : ""
        FileHandle.standardError.write(Data("\rDownloading \(model): \(percent)%\(lineEnd)".utf8))
    }
}
