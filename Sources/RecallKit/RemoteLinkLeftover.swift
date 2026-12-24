import Darwin
import Foundation

package struct RemoteLinkLeftover: Sendable {
    package enum Outcome: Equatable, Sendable {
        case nothing, ended, inUse, unsure
    }

    struct Record: Codable, Equatable {
        let pid: Int32
        let start: Date
        let program: String
    }

    package static let fileName = "remote-link.json"

    private let file: URL
    private let program: String
    private let patience: TimeInterval
    private let forcedPatience: TimeInterval

    package init(
        file: URL,
        program: String,
        patience: TimeInterval = 2,
        forcedPatience: TimeInterval = 2
    ) {
        self.file = file
        self.program = program
        self.patience = patience
        self.forcedPatience = forcedPatience
    }

    package static func file(in directory: URL) -> URL {
        URL(fileURLWithPath: resolved(directory.path), isDirectory: true)
            .appendingPathComponent(fileName)
    }

    package func note(_ pid: Int32) throws {
        guard case .running(let path, let start) = UpdateProcessProbe.inspect(pid),
            path == Self.resolved(program)
        else { throw CocoaError(.fileReadUnknown) }
        let staging = file.deletingLastPathComponent()
            .appendingPathComponent(".remote-link-\(UUID())")
        defer { unlink(staging.path) }
        let data = try JSONEncoder().encode(Record(pid: pid, start: start, program: path))
        guard
            FileManager.default.createFile(
                atPath: staging.path,
                contents: data,
                attributes: [.posixPermissions: 0o600]
            ),
            try Data(contentsOf: staging) == data, rename(staging.path, file.path) == 0
        else { throw CocoaError(.fileWriteUnknown) }
    }

    package func forget(_ pid: Int32) {
        guard let saved = try? read(), saved.pid == pid else { return }
        forget(saved)
    }

    package func end() -> Outcome {
        let saved: Record
        do {
            guard let found = try read() else { return .nothing }
            saved = found
        } catch { return .unsure }
        guard saved.pid > 1, saved.program == Self.resolved(program) else { return .unsure }
        switch look(for: saved) {
        case .gone:
            forget(saved)
            return .nothing
        case .unknown: return .unsure
        case .attached: return .inUse
        case .leftBehind: break
        }
        for (signal, wait) in [(SIGTERM, patience), (SIGKILL, forcedPatience)] {
            guard look(for: saved) == .leftBehind else { break }
            _ = kill(saved.pid, signal)
            let until = ContinuousClock.now.advanced(by: .seconds(wait))
            while look(for: saved) != .gone, ContinuousClock.now < until { usleep(20_000) }
        }
        guard look(for: saved) == .gone else { return .unsure }
        forget(saved)
        return .ended
    }

    private enum Sight { case gone, unknown, attached, leftBehind }

    private func look(for saved: Record) -> Sight {
        switch UpdateProcessProbe.inspect(saved.pid) {
        case .gone: return .gone
        case .unknown: return .unknown
        case .running(let path, let start):
            guard start == saved.start else { return .gone }
            guard path == saved.program, let parent = UpdateProcessProbe.parent(of: saved.pid)
            else { return .unknown }
            return parent == 1 ? .leftBehind : .attached
        }
    }

    private func read() throws -> Record? {
        guard let data = try UpdateLocalFile.read(file, limit: 8192, ownerOnly: true) else {
            return nil
        }
        return try JSONDecoder().decode(Record.self, from: data)
    }

    private func forget(_ saved: Record) {
        guard let now = try? read(), now == saved else { return }
        unlink(file.path)
    }

    private static func resolved(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }
}
