import Foundation
import RecallStorage
import os

nonisolated enum MeetingNoteOutcome: Equatable, Sendable {
    case saved
    case deleted
    case failed(full: Bool)
}

@MainActor
final class MeetingNoteKeeper {
    typealias IsWanted = @Sendable () -> Bool
    typealias Save = @Sendable (MeetingNote, Bool, RecallDatabase, IsWanted) throws -> Bool
    typealias Scrub = @Sendable (RecallDatabase) -> DeletedRecords

    private struct Job: Sendable {
        let note: MeetingNote
        let isStored: OSAllocatedUnfairLock<Bool>
        let database: RecallDatabase
        let revision: Int
        let isDropped: OSAllocatedUnfairLock<Bool>
    }

    var changed: (String, MeetingNoteOutcome) -> Void = { _, _ in }
    private let queue = DispatchQueue(label: "recall.meeting-notes", qos: .userInitiated)
    private let pause: Duration
    private let longestWait: Duration
    private let retry: Duration
    private let write: Save
    private let scrub: Scrub
    private let scrubbing = DispatchQueue(label: "recall.meeting-notes.scrub", qos: .utility)
    private var waiting: [String: Job] = [:]
    private var stored: [String: OSAllocatedUnfairLock<Bool>] = [:]
    private var deleted: Set<String> = []
    private var waitingSince: ContinuousClock.Instant?
    private var revision = 0
    private var copied: [String: Int] = [:]
    private var timer: Task<Void, Never>?

    init(
        pause: Duration = .seconds(1),
        longestWait: Duration = .seconds(5),
        retry: Duration = .seconds(5),
        write: @escaping Save = {
            try $2.meetingNotes.save($0, isStored: $1, isWanted: $3)
        },
        scrub: @escaping Scrub = { $0.finishDeletion() }
    ) {
        self.pause = pause
        self.longestWait = longestWait
        self.retry = retry
        self.scrub = scrub
        self.write = write
    }

    var isWaiting: Bool { !waiting.isEmpty }

    var waitingNotes: [MeetingNote] { waiting.values.map(\.note).sorted { $0.start < $1.start } }

    var uncopiedNotes: [MeetingNote] {
        waitingNotes.filter { copied[$0.id] != waiting[$0.id]?.revision }
    }

    func noteCopied(_ id: String) { copied[id] = waiting[id]?.revision }

    func isWaiting(_ id: String) -> Bool { waiting[id] != nil }

    func waitingNote(where matches: (MeetingNote) -> Bool) -> MeetingNote? {
        waitingNotes.first(where: matches)
    }

    func isDeleted(_ id: String) -> Bool { deleted.contains(id) }

    func opened(_ id: String) { isStored(id).withLock { $0 = true } }

    func isStored(_ id: String) -> OSAllocatedUnfairLock<Bool> {
        if let known = stored[id] { return known }
        let new = OSAllocatedUnfairLock(initialState: false)
        stored[id] = new
        return new
    }

    func keep(_ note: MeetingNote, in database: RecallDatabase) {
        guard !deleted.contains(note.id) else { return }
        revision += 1
        waiting[note.id] = Job(
            note: note,
            isStored: isStored(note.id),
            database: database,
            revision: revision,
            isDropped: waiting[note.id]?.isDropped ?? OSAllocatedUnfairLock(initialState: false)
        )
        let now = ContinuousClock.now
        let since = waitingSince ?? now
        waitingSince = since
        schedule(after: min(pause, max(.zero, longestWait - since.duration(to: now))))
    }

    func saveSoon() {
        guard isWaiting else { return }
        timer?.cancel()
        waitingSince = nil
        let jobs = Array(waiting.values)
        queue.async { [write] in
            let outcomes = jobs.map { Self.run($0, write) }
            Task { @MainActor [weak self] in self?.finish(jobs, outcomes) }
        }
    }

    @discardableResult
    func saveNow(within limit: TimeInterval = 2) -> Bool {
        guard isWaiting else { return true }
        timer?.cancel()
        waitingSince = nil
        let jobs = Array(waiting.values)
        let reply = OSAllocatedUnfairLock<[MeetingNoteOutcome]?>(initialState: nil)
        let isHandled = OSAllocatedUnfairLock(initialState: false)
        let done = DispatchSemaphore(value: 0)
        queue.async { [write] in
            let outcomes = jobs.map { Self.run($0, write) }
            reply.withLock { $0 = outcomes }
            done.signal()
            Task { @MainActor [weak self] in
                guard !isHandled.withLock({ $0 }) else { return }
                self?.finish(jobs, outcomes)
            }
        }
        guard done.wait(timeout: .now() + limit) == .success,
            let outcomes = reply.withLock({ $0 })
        else { return false }
        isHandled.withLock { $0 = true }
        finish(jobs, outcomes)
        return !isWaiting
    }

    func settled() async {
        await withCheckedContinuation { settled in
            queue.async { settled.resume() }
        }
    }

    func forget(_ id: String) {
        drop(id)
    }

    @discardableResult
    private func drop(_ id: String) -> Job? {
        let job = waiting.removeValue(forKey: id)
        job?.isDropped.withLock { $0 = true }
        return job
    }

    func waitingIDs(from start: Date) -> Set<String> {
        Set(waiting.values.map(\.note).filter { $0.end > start || $0.editedAt >= start }.map(\.id))
    }

    func forgetForDeletion(from start: Date?) {
        if let start {
            for id in waitingIDs(from: start) { drop(id) }
        } else {
            for (id, job) in waiting where !job.isStored.withLock({ $0 }) { drop(id) }
        }
    }

    func forgetAll() {
        timer?.cancel()
        waitingSince = nil
        for id in waiting.keys { drop(id) }
    }

    func delete(
        _ id: String,
        from database: RecallDatabase,
        removed: @escaping @MainActor () -> Void = {},
        done: @escaping @MainActor (Result<DeletedRecords, any Error>) -> Void
    ) {
        let held = drop(id)
        deleted.insert(id)
        queue.async { [scrub, scrubbing] in
            do {
                try database.deleteMeetingNote(id: id)
            } catch {
                Task { @MainActor [weak self] in
                    self?.deleted.remove(id)
                    if let held { self?.keep(held.note, in: held.database) }
                    done(.failure(error))
                }
                return
            }
            Task { @MainActor in removed() }
            scrubbing.async {
                let records = scrub(database)
                Task { @MainActor in done(.success(records)) }
            }
        }
    }

    private func schedule(after delay: Duration) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.saveSoon()
        }
    }

    private func finish(_ jobs: [Job], _ outcomes: [MeetingNoteOutcome]) {
        for (job, outcome) in zip(jobs, outcomes) {
            let id = job.note.id
            let isLatest = waiting[id]?.revision == job.revision
            switch outcome {
            case .saved:
                guard isLatest else { continue }
                waiting[id] = nil
            case .deleted:
                waiting[id] = nil
                deleted.insert(id)
            case .failed:
                guard isLatest else { continue }
                schedule(after: retry)
            }
            changed(id, outcome)
        }
    }

    nonisolated private static func run(_ job: Job, _ write: Save) -> MeetingNoteOutcome {
        do {
            let isSaved = try write(
                job.note,
                job.isStored.withLock { $0 },
                job.database,
                { !job.isDropped.withLock { $0 } }
            )
            guard isSaved else { return .deleted }
            job.isStored.withLock { $0 = true }
            return .saved
        } catch {
            return .failed(full: (error as? StorageError)?.isDiskFull == true)
        }
    }
}
