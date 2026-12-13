import Foundation
import RecallKit

public final class MCPActivity: @unchecked Sendable {
    private let dataDirectory: URL
    private let registration: UUID?
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var status: ClaudeStatus?

    public init(
        dataDirectory: URL,
        registration: UUID? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.dataDirectory = dataDirectory
        self.registration = registration
        self.now = now
    }

    func connected(client: String?) {
        let name = ClaudeStatus.clientName(client)
        let date = now()
        save { $0 = ClaudeStatus(client: name, connectedAt: date, receipt: savedReceipt()) }
    }

    func initialized(client: String) {
        if let registration {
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
        let snapshot = lock.withLock {
            change(&status)
            return status
        }
        guard let snapshot else { return }
        do {
            try ClaudeStatusFile.write(snapshot, in: dataDirectory)
        } catch {
            FileHandle.standardError.write(
                Data("recall mcp: could not save \(ClaudeStatusFile.fileName): \(error)\n".utf8)
            )
        }
    }
}
