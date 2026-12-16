import Darwin
import Foundation

extension UpdateAssessment.SignedReview {
    func encodedForStaging() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

struct UpdateStage {
    let review: UpdateAssessment.SignedReview
    let candidate: URL
    private let directory: URL
    private let bytes: Data

    init(in directory: URL, assessment: UpdateAssessment) throws {
        guard let stage = try Self.loadIfPresent(in: directory, assessment: assessment)
        else { throw UpdateJournal.Failure.unavailable }
        self = stage
    }

    private init(in directory: URL, assessment: UpdateAssessment, bytes: Data) throws {
        guard
            let review = try? JSONDecoder().decode(UpdateAssessment.SignedReview.self, from: bytes),
            try review.encodedForStaging() == bytes
        else { throw UpdateJournal.Failure.invalidRecord }
        guard try assessment.authenticates(review)
        else { throw UpdateJournal.Failure.ineligible }
        self.review = review
        self.candidate = directory.appendingPathComponent("Alternate.app", isDirectory: true)
        self.directory = directory
        self.bytes = bytes
    }

    static func loadIfPresent(in directory: URL, assessment: UpdateAssessment) throws -> Self? {
        guard let bytes = try stagedReview(in: directory) else { return nil }
        return try Self(in: directory, assessment: assessment, bytes: bytes)
    }

    func validate() throws {
        guard let current = try Self.stagedReview(in: directory)
        else { throw UpdateJournal.Failure.unavailable }
        guard current == bytes else { throw UpdateJournal.Failure.conflict }
    }

    private static func stagedReview(in directory: URL) throws -> Data? {
        guard directory.isFileURL, directory.host(percentEncoded: false)?.isEmpty != false,
            !directory.path.utf8.contains(0)
        else { throw UpdateJournal.Failure.unavailable }
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard folder >= 0 else {
            if errno == ENOENT { return nil }
            throw UpdateJournal.Failure.unavailable
        }
        defer { close(folder) }
        var info = stat()
        guard fstat(folder, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
        else { throw UpdateJournal.Failure.unavailable }
        let fd = openat(folder, "review.json", O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw UpdateJournal.Failure.unavailable
        }
        let input = FileHandle(fileDescriptor: fd)
        defer { try? input.close() }
        let limit = 16 * 1024
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
            info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
            info.st_size > 0, info.st_size <= limit,
            let bytes = try input.read(upToCount: limit + 1), bytes.count == info.st_size
        else { throw UpdateJournal.Failure.invalidRecord }
        return bytes
    }
}

extension UpdateDelivery {
    init(
        activation: UpdateActivation,
        coordinator: UpdateCoordinator,
        from origin: UpdateJournal.Origin,
        installed: URL,
        stagedIn directory: URL,
        segment: UpdateTransaction.Segment,
        idle: @escaping () throws -> Bool
    ) throws {
        let stage = try UpdateStage(in: directory, assessment: coordinator.assessment)
        try self.init(
            activation: activation,
            coordinator: coordinator,
            from: origin,
            installed: installed,
            candidate: stage.candidate,
            review: stage.review,
            segment: segment,
            validateStage: stage.validate,
            idle: idle
        )
    }
}
