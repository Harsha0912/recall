import CryptoKit
import Foundation

struct UpdateCadenceHistory: UpdateCadence.History {
    struct Record: Codable, Identifiable {
        let id: UUID
        let state: UpdateCadence.State
    }

    private let file: UpdateRecordFile<Record>

    init(directory: URL, key: SymmetricKey, assessment: UpdateAssessment) {
        let purpose =
            Data("recall-update-cadence-v1".utf8)
            + assessment.publicKey.rawRepresentation + Data(assessment.channel.utf8)
        file = UpdateRecordFile(
            directory: directory,
            key: key,
            purpose: purpose,
            kind: .cadence,
            limit: 4096
        )
    }

    func bootstrap(at time: Date) throws {
        guard Int64(exactly: time.timeIntervalSince1970.rounded(.down)) != nil else {
            throw UpdateCadence.Failure.discontinuity
        }
        try file.withExclusiveAccess { existing, save in
            guard existing == nil else { throw UpdateJournal.Failure.conflict }
            let initial = UpdateCadence.State(daily: .first, lastObserved: time)
            try save(Record(id: UUID(), state: initial), 0)
        }
    }

    func withExclusiveAccess<T>(
        _ body: (UpdateCadence.State?, (UpdateCadence.State) throws -> Void) throws -> T
    ) throws -> T {
        do {
            return try file.withExclusiveAccess { stored, save in
                guard var current = stored?.state else { throw UpdateCadence.Failure.discontinuity }
                return try withoutActuallyEscaping(save) { write in
                    try body(current) { next in
                        guard next.lastObserved >= current.lastObserved,
                            next.daily == current.daily || next.daily == .checked(next.lastObserved)
                        else { throw UpdateCadence.Failure.discontinuity }
                        try write(Record(id: UUID(), state: next), 0)
                        current = next
                    }
                }
            }
        } catch UpdateJournal.Failure.busy {
            throw UpdateCadence.Failure.busy
        }
    }
}
