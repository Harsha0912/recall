import CryptoKit
import Darwin
import Foundation

struct UpdateProducer {
    private typealias Failure = UpdateJournal.Failure
    let assessment: UpdateAssessment
    let now: () -> Date

    func proposal(
        installed: URL,
        candidate: URL,
        installedSequence: UInt64,
        candidateSequence: UInt64,
        issuedAt: Int64,
        expiresAt: Int64
    ) throws -> UpdateAssessment.Review {
        let payload = UpdateAssessment.Review(
            channel: assessment.channel,
            installed: try assessment.identity.inspect(bundle: installed),
            candidate: try assessment.identity.inspect(bundle: candidate),
            installedSequence: installedSequence,
            candidateSequence: candidateSequence,
            issuedAt: issuedAt,
            expiresAt: expiresAt
        )
        try verify(payload, installed: installed, candidate: candidate)
        return payload
    }

    func verify(_ payload: UpdateAssessment.Review, installed: URL, candidate: URL) throws {
        guard payload.installed.revision != payload.candidate.revision,
            payload.issuedAt < payload.expiresAt
        else { throw Failure.ineligible }
        try assessment.identity.verifyUpgrade(
            installed: installed,
            candidate: candidate,
            approval: .init(installed: payload.installed, candidate: payload.candidate),
            review: (payload, assessment.publicKey.rawRepresentation),
            requireEnrollment: true
        )
    }

    func stage(
        installed: URL,
        candidate: URL,
        review: UpdateAssessment.SignedReview,
        in directory: URL
    ) throws {
        _ = try publish(installed: installed, candidate: candidate, review: review, in: directory)
    }

    func stageNext(
        candidate: URL,
        review: UpdateAssessment.SignedReview,
        in directory: URL,
        key: SymmetricKey,
        expected: UUID
    ) throws -> URL {
        let journal = UpdateJournal(directory: directory, key: key, assessment: assessment)
        let history = UpdateCadenceHistory(directory: directory, key: key, assessment: assessment)
        return try history.withExclusiveAccess { stored, _ in
            guard let stored, let prior = try journal.current(), prior.id == expected,
                let sequence = prior.sequence, sequence.activation != nil,
                now() >= max(stored.lastObserved, prior.transaction.lastObservation),
                review.payload.installedSequence == sequence.installed,
                review.payload.candidateSequence > sequence.highWater
            else { throw Failure.conflict }
            let installed = directory.appendingPathComponent("Current.app")
            let pending = try UpdateStage(
                in: directory.appendingPathComponent("pending-update"),
                assessment: assessment
            )
            let priorReview = pending.review.payload
            guard priorReview.installed == prior.transaction.previous.build,
                priorReview.candidate == prior.transaction.candidate,
                priorReview.candidateSequence == sequence.highWater,
                priorReview.issuedAt == sequence.issuedAt,
                priorReview.expiresAt == sequence.expiresAt
            else { throw Failure.conflict }
            guard prior.transaction.continuation?.build == review.payload.installed else {
                throw Failure.conflict
            }
            switch prior.transaction.step {
            case .updated:
                try verify(priorReview, installed: pending.candidate, candidate: installed)
            case .rolledBack, .cancelled:
                try verify(priorReview, installed: installed, candidate: pending.candidate)
            default: throw Failure.conflict
            }
            return try publish(
                installed: installed,
                candidate: candidate,
                review: review,
                in: directory
            ) {
                try pending.validate()
                guard try journal.current()?.id == expected else { throw Failure.conflict }
            }
        }
    }

    private func publish(
        installed: URL,
        candidate: URL,
        review: UpdateAssessment.SignedReview,
        in directory: URL,
        replace: (() throws -> Void)? = nil
    ) throws -> URL {
        let start = now()
        let payload = review.payload
        guard try assessment.authenticates(review),
            start >= Date(timeIntervalSince1970: Double(payload.issuedAt)),
            start < Date(timeIntervalSince1970: Double(payload.expiresAt)),
            directory.isFileURL, directory.host(percentEncoded: false)?.isEmpty != false,
            !directory.path.utf8.contains(0)
        else { throw Failure.ineligible }
        try verify(payload, installed: installed, candidate: candidate)
        let root = open(directory.path, O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard root >= 0 else { throw Failure.unavailable }
        defer { close(root) }
        var info = stat()
        let name = (replace == nil ? ".pending-" : ".retained-") + UUID().uuidString
        guard fstat(root, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
            mkdirat(root, name, 0o700) == 0
        else { throw Failure.unavailable }
        let scratch = directory.appendingPathComponent(name, isDirectory: true)
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: scratch) } }
        let file = openat(
            root,
            name + "/review.json",
            O_CREAT | O_WRONLY | O_EXCL | O_CLOEXEC | O_NOFOLLOW_ANY,
            0o600
        )
        guard file >= 0 else { throw Failure.unavailable }
        let output = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        try output.write(contentsOf: review.encodedForStaging())
        try output.synchronize()
        try output.close()
        let stage = try UpdateStage(in: scratch, assessment: assessment)
        try FileManager.default.copyItem(at: candidate, to: stage.candidate)
        try verify(payload, installed: installed, candidate: stage.candidate)
        try stage.validate()
        try replace?()
        let flags = UInt32(replace == nil ? RENAME_EXCL : RENAME_SWAP)
        let finish = now()
        guard finish >= start, finish < Date(timeIntervalSince1970: Double(payload.expiresAt)),
            renameatx_np(root, name, root, "pending-update", flags) == 0
        else { throw Failure.conflict }
        published = true
        return scratch
    }
}
