import Foundation
import RecallKit
import RecallStorage

public final class MCPActivity: @unchecked Sendable {
    private let dataDirectory: URL
    private let registration: UUID?
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var status: ClaudeStatus?
    private var place: HistoryPlace?

    public init(
        dataDirectory: URL,
        registration: UUID? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.dataDirectory = dataDirectory
        self.registration = registration
        self.now = now
        place = HistoryFileID(path: dataDirectory.path).map(HistoryPlace.folder)
    }

    func follow(_ database: RecallDatabase) {
        lock.withLock { place = .database(database) }
    }

    private var isInPlace: Bool {
        lock.withLock { place }?.holds(dataDirectory) ?? true
    }

    func connected(client: String?) {
        let name = ClaudeStatus.clientName(client)
        let date = now()
        save { $0 = ClaudeStatus(client: name, connectedAt: date, receipt: savedReceipt()) }
    }

    func initialized(client: String) {
        if let registration, isInPlace {
            try? AIApp.recordInitialization(
                registration: registration,
                client: client,
                in: dataDirectory,
                at: now()
            )
        }
    }

    func calledTool(_ tool: String, bytes: Int) {
        let time = now()
        save { status in
            if status == nil {
                status = ClaudeStatus(client: ClaudeStatus.unknownClient, connectedAt: time)
            }
            status?.receipt = savedReceipt()
            status?.record(tool: tool, bytes: bytes, at: time)
        }
    }

    private func savedReceipt() -> CallReceipt? {
        (try? ClaudeStatusFile.read(in: dataDirectory))?.receipt
    }

    private func save(_ change: (inout ClaudeStatus?) -> Void) {
        guard isInPlace else { return }
        let snapshot = lock.withLock {
            change(&status)
            return status
        }
        guard let snapshot else { return }
        do {
            try write(snapshot)
        } catch is HistoryMoved {
            return
        } catch {
            FileHandle.standardError.write(
                Data("recall mcp: could not save \(ClaudeStatusFile.fileName): \(error)\n".utf8)
            )
        }
    }

    private func write(_ status: ClaudeStatus) throws {
        if let place = lock.withLock({ place }) {
            try place.replace(
                ClaudeStatusFile.fileName,
                with: ClaudeStatusFile.encoded(status),
                in: dataDirectory
            )
            return
        }
        try ClaudeStatusFile.write(status, in: dataDirectory)
        lock.withLock {
            if place == nil {
                place = HistoryFileID(path: dataDirectory.path).map(HistoryPlace.folder)
            }
        }
    }
}
