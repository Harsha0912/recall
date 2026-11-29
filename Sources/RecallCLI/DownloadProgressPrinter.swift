import Foundation
import RecallAudio

/// Prints model download progress on one line of standard error, such as
/// "Downloading Parakeet v2 (English): 42%", so it never mixes with the
/// transcript on standard output.
///
/// Downloads report from other threads, so a lock guards the last percent
/// printed per model. That is also why it is `@unchecked Sendable`.
final class DownloadProgressPrinter: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPercent: [String: Int] = [:]

    /// Pass this as a `ModelProgressHandler`.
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
