import Foundation

public struct ProcessResult: Sendable {
    public let status: Int32
    public let output: String
}

public struct ProcessTookTooLong: Error, CustomStringConvertible {
    public let description: String
}

public final class TestProcess: @unchecked Sendable {
    private let process = Process()
    private let output = ProcessOutput()
    private let name: String

    public init(
        _ executable: URL,
        _ arguments: [String] = [],
        environment: [String: String]? = nil,
        folder: URL? = nil,
        input: Data? = nil,
        mergingErrors: Bool = true
    ) throws {
        name = ([executable.lastPathComponent] + arguments).joined(separator: " ")
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let folder { process.currentDirectoryURL = folder }
        let printed = Pipe()
        process.standardOutput = printed
        if mergingErrors { process.standardError = printed }
        let typed = input.map { _ in Pipe() }
        process.standardInput = typed ?? FileHandle.nullDevice
        try process.run()
        output.read(printed.fileHandleForReading)
        if let input, let typed { Self.write(input, to: typed.fileHandleForWriting) }
    }

    public var id: pid_t { process.processIdentifier }
    public var isRunning: Bool { process.isRunning }

    public func stop() {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    public func finish(within seconds: Double = 300) async throws -> ProcessResult {
        defer { stop() }
        let limit = ContinuousClock.now + .seconds(seconds)
        while process.isRunning || !output.ended {
            guard ContinuousClock.now < limit else {
                let state =
                    process.isRunning ? "was still running" : "ended but its output stayed open"
                throw ProcessTookTooLong(
                    description: "\(name) \(state) after \(seconds) seconds. Output: \(output.text)"
                )
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return ProcessResult(status: process.terminationStatus, output: output.text)
    }

    private static func write(_ input: Data, to handle: FileHandle) {
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global().async {
            try? handle.write(contentsOf: input)
            try? handle.close()
        }
    }
}

public func runProcess(
    _ executable: URL,
    _ arguments: [String] = [],
    environment: [String: String]? = nil,
    folder: URL? = nil,
    input: Data? = nil,
    mergingErrors: Bool = true,
    within seconds: Double = 300
) async throws -> ProcessResult {
    try await TestProcess(
        executable,
        arguments,
        environment: environment,
        folder: folder,
        input: input,
        mergingErrors: mergingErrors
    ).finish(within: seconds)
}

private final class ProcessOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var isOver = false

    func read(_ handle: FileHandle) {
        handle.readabilityHandler = { [self] handle in
            let more = handle.availableData
            lock.withLock {
                data.append(more)
                isOver = more.isEmpty
            }
            if more.isEmpty { handle.readabilityHandler = nil }
        }
    }

    var ended: Bool { lock.withLock { isOver } }
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}
