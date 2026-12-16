import CryptoKit
import Darwin
import Foundation
import os

package struct UpdateActivation: Sendable {
    package enum Trigger: String, Codable, Sendable { case manual, daily }

    package struct Offer: Equatable, Sendable {
        package let id: UUID
        package let candidate: String
        package let nextDaily: Date
        package let requested: Bool
    }

    private enum Phase: Codable {
        case pending
        case requested(Trigger)
        case taken
    }

    private struct Record: Codable, Identifiable {
        var id = UUID()
        var generation: UInt64 = 0
        let offerID: UUID
        let candidate: String
        let nextDaily: Date
        let expires: Date
        var observed: Date
        var phase: Phase = .pending
        var consumedTrigger: Trigger?

        var offer: Offer {
            let requested = if case .pending = phase { false } else { true }
            return Offer(
                id: offerID,
                candidate: candidate,
                nextDaily: nextDaily,
                requested: requested
            )
        }
    }

    private typealias Failure = UpdateJournal.Failure
    private let directory: URL
    private let key: SymmetricKey
    let installed: String

    package static func busy(_ error: any Error) -> Bool {
        if case UpdateJournal.Failure.busy = error { return true }
        return false
    }
    private struct Watermark: Sendable {
        var generation: UInt64 = 0
        var observed: Date?
    }

    private let highWater = OSAllocatedUnfairLock(initialState: Watermark())

    package init(directory: URL, key: SymmetricKey, installed: String) {
        self.directory = directory
        self.key = key
        self.installed = installed
    }

    private func valid(_ revision: String) -> Bool {
        revision.utf8.count == 40 && revision.wholeMatch(of: /[0-9a-f]{40}/) != nil
    }

    private func valid(_ date: Date) -> Bool {
        Int64(exactly: date.timeIntervalSince1970.rounded(.down)) != nil
    }

    private func access<T>(
        at now: Date,
        create: Bool = false,
        _ body: (Record?, (Record) throws -> Void) throws -> T
    ) throws -> T {
        guard directory.isFileURL, key.bitCount == 256, valid(installed), valid(now)
        else { throw Failure.ineligible }
        let root = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard root >= 0 else { throw Failure.unavailable }
        defer { close(root) }
        let name = "update-session"
        if create {
            guard mkdirat(root, name, 0o700) == 0 || errno == EEXIST else {
                throw Failure.unavailable
            }
        } else {
            var info = stat()
            if fstatat(root, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                guard errno == ENOENT else { throw Failure.unavailable }
                return try body(nil) { _ in throw Failure.unavailable }
            }
        }
        let file = UpdateRecordFile<Record>(
            directory: directory.appendingPathComponent(name, isDirectory: true),
            key: key,
            purpose: Data(("recall-update-activation-v1:" + installed).utf8),
            kind: .activation,
            limit: 4096
        )
        return try file.withExclusiveAccess { stored, save in
            let generation = stored?.generation ?? 0
            guard generation < UInt64.max
            else { throw Failure.conflict }
            if let stored {
                guard valid(stored.candidate), stored.candidate != installed,
                    valid(stored.nextDaily), valid(stored.expires), valid(stored.observed),
                    now >= stored.observed
                else { throw Failure.invalidRecord }
            }
            try highWater.withLock { mark in
                guard generation >= mark.generation, now >= (mark.observed ?? now)
                else { throw Failure.conflict }
                mark = Watermark(generation: generation, observed: now)
            }
            return try withoutActuallyEscaping(save) { save in
                func write(_ record: Record) throws {
                    var next = record
                    next.id = UUID()
                    next.generation = generation + 1
                    next.observed = now
                    try save(next, 0)
                    highWater.withLock { $0.generation = generation + 1 }
                }
                if let stored, now >= stored.expires, stored.observed < stored.expires {
                    try write(stored)
                }
                return try body(stored, write)
            }
        }
    }

    package func offer(candidate: String, nextDaily: Date, at now: Date, expires: Date) throws
        -> Offer
    {
        guard valid(candidate), candidate != installed, valid(nextDaily), valid(expires),
            expires > now, expires.timeIntervalSince(now) <= 300
        else { throw Failure.ineligible }
        return try access(at: now, create: true) { stored, save in
            if let stored, now < stored.expires, case .requested = stored.phase {
                throw Failure.conflict
            }
            let record = Record(
                offerID: UUID(),
                candidate: candidate,
                nextDaily: nextDaily,
                expires: expires,
                observed: now
            )
            try save(record)
            return record.offer
        }
    }

    package func current(at now: Date) throws -> Offer? {
        try access(at: now) { record, _ in
            guard let record else { return nil }
            if case .taken = record.phase { return nil }
            return now < record.expires ? record.offer : nil
        }
    }

    package func request(
        _ trigger: Trigger,
        expected: UUID,
        at now: Date,
        authorize: () -> Bool = { true }
    ) throws -> Offer {
        try access(at: now) { record, save in
            guard var record, record.offerID == expected, case .pending = record.phase
            else { throw Failure.conflict }
            guard now < record.expires, trigger == .manual || now >= record.nextDaily, authorize()
            else { throw Failure.ineligible }
            record.phase = .requested(trigger)
            try save(record)
            return record.offer
        }
    }

    struct Receipt: Codable, Equatable {
        let id: UUID
        let trigger: Trigger
        let candidate: String

        fileprivate init(offer: Offer, trigger: Trigger) {
            id = offer.id
            self.trigger = trigger
            candidate = offer.candidate
        }
    }

    func validate(_ receipt: Receipt, at now: Date) throws {
        try access(at: now) { record, _ in
            guard let record, record.offerID == receipt.id, record.candidate == receipt.candidate,
                now < record.expires, record.consumedTrigger == receipt.trigger,
                case .taken = record.phase
            else { throw Failure.ineligible }
        }
    }

    package func take(expected: UUID, at now: Date) throws -> Trigger? {
        try consume(expected: expected, at: now)?.trigger
    }

    func consume(expected: UUID, at now: Date) throws -> Receipt? {
        try access(at: now) { record, save in
            guard var record, record.offerID == expected else { throw Failure.conflict }
            guard now < record.expires, case .requested(let trigger) = record.phase else {
                return nil
            }
            record.consumedTrigger = trigger
            record.phase = .taken
            try save(record)
            return Receipt(offer: record.offer, trigger: trigger)
        }
    }
}
