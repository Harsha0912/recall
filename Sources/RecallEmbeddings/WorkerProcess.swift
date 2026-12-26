import Foundation

final class WorkerProcess: @unchecked Sendable {
    private let process = Process()
    let input = WorkerInput()
    private let output = Pipe()
    let queue = DispatchQueue(label: "recall.embedding-worker")
    private let alarms = DispatchQueue(label: "recall.embedding-worker-alarm")
    private let exited = DispatchSemaphore(value: 0)
    private let timeoutLock = NSLock()
    private var buffer = Data()
    private var timedOut = false

    init(launch: EmbeddingWorkerLaunch) throws {
        process.executableURL = launch.executable
        process.arguments = launch.arguments
        process.environment = launch.environment
        process.standardInput = input.pipe
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.terminationHandler = { [exited] _ in exited.signal() }
        try process.run()
    }

    deinit {
        stop()
    }

    var processIdentifier: Int32 { process.processIdentifier }

    func exchange(_ line: String, timeout: Duration) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(
                    with: Result { try self.blockingExchange(line, timeout: timeout) }
                )
            }
        }
    }

    func stop() {
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        queue.async { [input] in input.close() }
    }

    private func blockingExchange(_ line: String, timeout: Duration) throws -> String {
        let alarm = DispatchWorkItem { [weak self] in self?.killForTimeout() }
        alarms.asyncAfter(deadline: .now() + timeout.timeInterval, execute: alarm)
        defer { alarm.cancel() }
        do {
            try input.write(Data((line + "\n").utf8))
        } catch {
            if process.isRunning, exited.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
                killForTimeout()
            }
            throw stoppedError(timeout: timeout)
        }
        while true {
            if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let reply = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...newline)
                return reply
            }
            guard let chunk = readAvailable(), !chunk.isEmpty else {
                throw stoppedError(timeout: timeout)
            }
            buffer.append(chunk)
        }
    }

    private func readAvailable() -> Data? {
        var bytes = [UInt8](repeating: 0, count: 64 * 1024)
        let descriptor = output.fileHandleForReading.fileDescriptor
        while true {
            let count = bytes.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count >= 0 {
                return Data(bytes[0..<count])
            }
            if errno != EINTR {
                return nil
            }
        }
    }

    private func killForTimeout() {
        guard process.isRunning else { return }
        timeoutLock.withLock { timedOut = true }
        kill(process.processIdentifier, SIGKILL)
    }

    private func stoppedError(timeout: Duration) -> EmbeddingWorkerError {
        if process.isRunning {
            _ = exited.wait(timeout: .now() + 1)
        }
        let killed = timeoutLock.withLock { timedOut }
        let timeoutError = EmbeddingWorkerError.timedOut(seconds: Int(timeout.timeInterval))
        guard !process.isRunning else {
            return killed ? timeoutError : .failed("Worker output closed without an exit status")
        }
        let status = process.terminationStatus
        if process.terminationReason == .exit {
            return .exited(status: status)
        }
        return killed && status == SIGKILL ? timeoutError : .crashed(signal: status)
    }
}

final class WorkerInput: @unchecked Sendable {
    let pipe = Pipe()
    private(set) var isClosed = false

    func write(_ data: Data) throws {
        guard !isClosed else { throw POSIXError(.EPIPE) }
        try pipe.fileHandleForWriting.write(contentsOf: data)
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        try? pipe.fileHandleForWriting.close()
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
