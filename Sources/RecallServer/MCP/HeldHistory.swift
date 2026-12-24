import Darwin
import Foundation
import RecallStorage

package final class HeldHistory: @unchecked Sendable {
    package static let quietLimit: TimeInterval = 300

    package enum Refusal: Error, Equatable, Sendable {
        case moved, newer, busy, unavailable

        package var message: String {
            switch self {
            case .moved:
                APIError.historyMoved.message
            case .newer:
                "Recall was updated since this session started, and its history now has a newer "
                    + "format. Start a new session to use Recall again."
            case .busy:
                "Another part of Recall is using the history right now. Ask again in a minute."
            case .unavailable:
                "Recall could not open its history or its settings. Open Recall.app to see what "
                    + "is wrong, then ask again."
            }
        }

        init(_ error: any Error) {
            switch error {
            case let refusal as Refusal: self = refusal
            case StorageError.historyMissing: self = .moved
            case let error as POSIXError where error.code == .ESTALE: self = .moved
            case StorageError.unknownSchemaVersion: self = .newer
            case StorageError.lockWaitTimedOut, StorageError.databaseInUseDuringUpgrade:
                self = .busy
            case StorageError.sqlite(let code, _) where [5, 6].contains(code & 0xff):
                self = .busy
            default: self = .unavailable
            }
        }
    }

    private struct Place {
        let path: String
        let id: HistoryFileID
        let seconds: Int
        let nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0, let id = HistoryFileID(path: url.path) else {
                return nil
            }
            path = url.path
            self.id = id
            seconds = info.st_birthtimespec.tv_sec
            nanoseconds = info.st_birthtimespec.tv_nsec
        }

        var isUnchanged: Bool {
            guard let now = Place(URL(fileURLWithPath: path)) else { return false }
            return now.id == id && now.seconds == seconds && now.nanoseconds == nanoseconds
        }
    }

    let fileID: HistoryFileID?
    private let place: Place?
    private let limit: TimeInterval
    private let queue: DispatchQueue
    private let sharing: ClaudeSharing
    private let reopen: @Sendable () throws -> RecallQueries?
    private let report: @Sendable (any Error) -> Void
    private let lock = NSLock()
    private var opened: RecallQueries?
    private var uses = 0
    private var round = 0

    package init(
        _ first: RecallQueries,
        limit: TimeInterval = quietLimit,
        queue: DispatchQueue = .global(qos: .utility),
        report: @escaping @Sendable (any Error) -> Void = { _ in },
        reopen: @escaping @Sendable () throws -> RecallQueries?
    ) {
        let database = first.database
        fileID = database.fileID
        place = Place(first.dataDirectory.appendingPathComponent(RecallDatabase.fileName))
            .flatMap { $0.id == database.fileID ? $0 : nil }
        self.limit = limit
        self.queue = queue
        self.report = report
        self.reopen = reopen
        sharing = ClaudeSharing(startingWith: database.sharingRules)
        opened = first.sharing(with: sharing)
        lock.withLock { arm() }
    }

    package var isOpen: Bool { lock.withLock { opened != nil } }

    func take() -> Result<RecallQueries, Refusal> {
        lock.withLock {
            round += 1
            do {
                let queries = try opened ?? openAgain()
                opened = queries
                uses += 1
                return .success(queries)
            } catch {
                report(error)
                return .failure(Refusal(error))
            }
        }
    }

    func putBack() {
        lock.withLock {
            uses -= 1
            if uses == 0 { arm() }
        }
    }

    private func openAgain() throws -> RecallQueries {
        guard let place, place.isUnchanged else { throw Refusal.moved }
        do {
            guard let queries = try reopen(), queries.database.fileID == place.id,
                place.isUnchanged
            else { throw Refusal.moved }
            return queries.sharing(with: sharing)
        } catch {
            guard place.isUnchanged else { throw Refusal.moved }
            throw error
        }
    }

    private func arm() {
        let round = round
        queue.asyncAfter(deadline: .now() + limit) { [weak self] in self?.letGo(after: round) }
    }

    private func letGo(after round: Int) {
        lock.withLock {
            guard uses == 0, self.round == round else { return }
            opened = nil
        }
    }
}
