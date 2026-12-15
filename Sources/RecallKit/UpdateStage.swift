import Darwin
import Foundation

extension UpdateAssessment.SignedReview {
    func encodedForStaging() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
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
        let bytes = try Self.stagedReview(in: directory)
        guard
            let review = try? JSONDecoder().decode(UpdateAssessment.SignedReview.self, from: bytes),
            try review.encodedForStaging() == bytes
        else { throw UpdateJournal.Failure.invalidRecord }
        guard try coordinator.assessment.authenticates(review)
        else { throw UpdateJournal.Failure.ineligible }
        try self.init(
            activation: activation,
            coordinator: coordinator,
            from: origin,
            installed: installed,
            candidate: directory.appendingPathComponent("Alternate.app", isDirectory: true),
            review: review,
            segment: segment,
            validateStage: {
                guard try Self.stagedReview(in: directory) == bytes
                else { throw UpdateJournal.Failure.conflict }
            },
            idle: idle
        )
    }

    private static func stagedReview(in directory: URL) throws -> Data {
        guard directory.isFileURL, directory.host(percentEncoded: false)?.isEmpty != false,
            !directory.path.utf8.contains(0)
        else { throw UpdateJournal.Failure.unavailable }
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard folder >= 0 else { throw UpdateJournal.Failure.unavailable }
        defer { close(folder) }
        var info = stat()
        guard fstat(folder, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
        else { throw UpdateJournal.Failure.unavailable }
        let fd = openat(folder, "review.json", O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw UpdateJournal.Failure.unavailable }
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
