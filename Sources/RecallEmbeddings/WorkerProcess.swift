import Foundation

public final class WorkerProcess: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let queue = DispatchQueue(label: "recall.embedding-worker")
    private let timeoutLock = NSLock()
    private var buffer = Data()
    private var timedOut = false
    private var hasExited = false
    private var exitWaiters: [CheckedContinuation<Void, Never>] = []

    convenience init(launch: EmbeddingWorkerLaunch) throws {
        try self.init(
            executable: launch.executable,
            arguments: launch.arguments,
            environment: launch.environment
        )
    }

    public init(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        qualityOfService: QualityOfService = .default
    ) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.qualityOfService = qualityOfService
        process.terminationHandler = { [weak self] _ in self?.noteExit() }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
    }

    deinit {
        stop()
    }

    public var processIdentifier: Int32 { process.processIdentifier }

    public func exchange(_ line: String, timeout: Duration) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(
                    with: Result { try self.blockingExchange(line, timeout: timeout) }
                )
            }
        }
    }

    public var isRunning: Bool { process.isRunning }

    public func exited() async {
        await withCheckedContinuation { continuation in
            let done = timeoutLock.withLock {
                if hasExited { return true }
                exitWaiters.append(continuation)
                return false
            }
            if done { continuation.resume() }
        }
    }

    private func noteExit() {
        let waiters = timeoutLock.withLock {
            hasExited = true
            defer { exitWaiters = [] }
            return exitWaiters
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    public func stop() {
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }

    private func blockingExchange(_ line: String, timeout: Duration) throws -> String {
        do {
            try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        } catch {
            throw stoppedError(timeout: timeout)
        }
        let alarm = DispatchWorkItem { [weak self] in self?.killForTimeout() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout.timeInterval, execute: alarm)
        defer { alarm.cancel() }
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
        timeoutLock.withLock { timedOut = true }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }

    private func stoppedError(timeout: Duration) -> EmbeddingWorkerError {
        process.waitUntilExit()
        if timeoutLock.withLock({ timedOut }) {
            return .timedOut(seconds: Int(timeout.timeInterval))
        }
        let status = process.terminationStatus
        return process.terminationReason == .uncaughtSignal
            ? .crashed(signal: status) : .exited(status: status)
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
