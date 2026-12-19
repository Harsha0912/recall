import Darwin
import Foundation
import RecallAudio

final class DownloadProgressPrinter: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPercent: [String: Int] = [:]

    private let output: FileHandle
    private let interactive: Bool

    init(output: FileHandle = .standardError, interactive: Bool? = nil) {
        self.output = output
        self.interactive = interactive ?? (isatty(output.fileDescriptor) != 0)
    }

    var report: ModelProgressHandler {
        { [self] model, fraction in show(model: model, fraction: fraction) }
    }

    private func show(model: String, fraction: Double) {
        guard fraction.isFinite else { return }
        let percent = Int(min(1, max(0, fraction)) * 100)
        lock.lock()
        defer { lock.unlock() }
        let previous = lastPercent[model]
        guard previous != percent, interactive || previous == nil else { return }
        lastPercent[model] = percent
        let lineEnd = percent == 100 ? "\n" : ""
        let message =
            interactive
            ? "\rPreparing \(model) component: \(percent)%\(lineEnd)"
            : "Preparing \(model)…\n"
        output.write(Data(message.utf8))
    }
}
