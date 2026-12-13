import CryptoKit
import Foundation
import RecallCore
import RecallDigest
import RecallStorage
import os

package struct DigestRunGuard: Sendable {
    private let database: DatabaseFileWatch
    private let control: RecordingControl
    private let stopped = OSAllocatedUnfairLock(initialState: false)

    package init(database: DatabaseFileWatch, control: RecordingControl) {
        self.database = database
        self.control = control
    }

    package func stop() {
        stopped.withLock { $0 = true }
    }

    package func shouldStop() -> Bool {
        if stopped.withLock({ $0 }) { return true }
        if !database.isStillThere() || (try? control.read().callMode) != false {
            stop()
        }
        return stopped.withLock { $0 }
    }
}

public struct DigestWriter: Sendable {
    public enum Outcome: Equatable, Sendable {
        case written(URL)
        case alreadyWritten(URL)
        case nothingRecorded
    }

    public static let note =
        "Prepared on this Mac. Digests may include short transcript excerpts selected by a "
        + "local model. Verify details against the original moments."

    private let database: RecallDatabase
    private let folder: DigestFolder
    private let generator: any DigestGenerating

    public init(database: RecallDatabase, folder: DigestFolder, generator: any DigestGenerating) {
        self.database = database
        self.folder = folder
        self.generator = generator
    }

    private var dataDirectory: URL { folder.url.deletingLastPathComponent() }

    public func writeFromCommand(day: String, force: Bool, databaseWatch: DatabaseFileWatch)
        async throws -> Outcome
    {
        let runGuard = DigestRunGuard(
            database: databaseWatch,
            control: RecordingControl(dataDirectory: dataDirectory)
        )
        let watcher = Task {
            while !Task.isCancelled {
                if runGuard.shouldStop() {
                    await generator.stop()
                    return
                }
                try await Task.sleep(for: .seconds(1))
            }
        }
        defer { watcher.cancel() }
        return try await write(day: day, force: force, byHand: force) { runGuard.shouldStop() }
    }

    public func write(
        day: String,
        force: Bool = false,
        byHand: Bool = false,
        now: Date = Date(),
        shouldStop: @Sendable () -> Bool = { false }
    ) async throws -> Outcome {
        guard let interval = DigestDay.interval(of: day, in: folder.calendar) else {
            throw DigestFailure.notADay(day)
        }
        try folder.checkConsent()
        if !force, folder.exists(day: day) {
            return .alreadyWritten(folder.fileURL(day: day))
        }
        let canRewrite = byHand && force
        guard !shouldStop() else { throw DigestFailure.stopped }
        var moments: [Moment] = []
        var transcripts: [TranscriptRecord] = []
        var pending = DigestState.Pending(
            id: UUID(),
            day: day,
            interval: interval,
            mayClearDeletion: canRewrite
        )
        var publication: DigestFolder.Publication = canRewrite ? .manual : .create
        var proof: DigestState.EarlyInputs?
        var keepExisting = false
        try DigestStateFile.update(in: dataDirectory) { state in
            if !canRewrite, state.isDeleted(day) {
                throw DigestFailure.dayDeleted(day)
            }
            try folder.checkConsent()
            if !canRewrite, !state.writtenEarly.contains(day) {
                if folder.exists(day: day) {
                    keepExisting = true
                    return
                }
                try folder.requireNewExport(day: day)
            }
            moments = try database.moments.moments(
                from: interval.start,
                to: interval.end,
                withText: false
            )
            transcripts = try database.transcripts.segments(
                from: interval.start,
                to: interval.end,
                withTextOnly: true
            )
            if !canRewrite, state.writtenEarly.contains(day) {
                let original: DigestFolder.SealedFile
                do {
                    original = try folder.sealedFile(day: day)
                } catch let error as POSIXError where error.code == .ENOENT {
                    throw DigestFailure.missingSealedDigest(day)
                }
                guard let prior = state.earlyInputs[day],
                    prior.moments >= 0, prior.transcripts >= 0,
                    Self.earlyInputs(
                        sealed: original.bytes,
                        moments: moments,
                        transcripts: transcripts,
                        prefix: prior
                    ) == prior
                else {
                    state.finishEarlyDay(day)
                    state.skipped[day] = .unverified
                    keepExisting = true
                    return
                }
                publication = .replace(original)
                proof = prior
            }
            var first = interval.start
            var last = interval.end
            for moment in moments {
                first = min(first, moment.timestamp)
                let through = moment.updatedAt ?? moment.timestamp
                last = max(
                    last,
                    Date(
                        timeIntervalSinceReferenceDate: through.timeIntervalSinceReferenceDate
                            .nextUp
                    )
                )
            }
            for transcript in transcripts {
                first = min(first, transcript.startedAt)
                last = max(last, transcript.endedAt)
            }
            if first < interval.start { pending.sourceStart = first.timeIntervalSinceReferenceDate }
            if last > interval.end { pending.sourceEnd = last.timeIntervalSinceReferenceDate }
            let deletionID = try DigestStateFile.deletions(in: dataDirectory)[day]
            state.pending = pending
            state.pending?.deletionID = deletionID
        }
        if keepExisting { return try retainedDigest(day: day) }
        var published = false
        defer {
            if !published {
                _ = try? DigestStateFile.update(in: dataDirectory) { state in
                    if state.pending?.id == pending.id { state.pending = nil }
                }
            }
        }
        guard !moments.isEmpty || !transcripts.isEmpty else {
            return .nothingRecorded
        }
        let screen = DigestScreenActivity(moments, calendar: folder.calendar)
        let evidence = DigestEvidence(transcripts: transcripts, calendar: folder.calendar)
        guard !shouldStop() else { throw DigestFailure.stopped }
        var sections = DigestSections(day: day, summary: "")
        if let prompt = evidence.prompt(day: day) {
            let generation = try await generator.generate(prompt)
            guard !shouldStop() else { throw DigestFailure.stopped }
            do {
                let answer = try DigestParser.sections(from: generation.text, day: day)
                sections = evidence.recap(answer, trimmedCharacters: generation.trimmedCharacters)
            } catch  where generation.stoppedAtLimit {
                throw DigestFailure.answerCutOff
            }
        }
        if sections.summary.isEmpty && !transcripts.isEmpty {
            sections.summary = "Speech was recorded. See the transcripts for context."
        }
        if !moments.isEmpty {
            sections.summary = [sections.summary, screen.summary].filter { !$0.isEmpty }
                .joined(separator: " ")
            sections.projects.append(.init(name: "On screen", notes: screen.highlights))
        }
        let markdown = DigestMarkdown.render(sections) + "\n" + Self.note + "\n"
        let directory = dataDirectory
        let file: URL? = try DigestStateFile.locked(in: directory) {
            guard !shouldStop() else { throw DigestFailure.stopped }
            var state = try DigestStateFile.read(in: directory)
            guard let active = state.pending, active.id == pending.id,
                active.day == day, active.interval == interval, active.coverage == pending.coverage
            else {
                throw DigestFailure.deletedMeanwhile(day)
            }
            try folder.checkConsent()
            if let proof, !state.writtenEarly.contains(day) || state.earlyInputs[day] != proof {
                return nil
            }
            let result: (url: URL, sealed: Data)
            do {
                result = try folder.write(
                    markdown,
                    day: day,
                    coverage: pending.coverage,
                    publication: publication,
                    shouldStop: shouldStop
                )
            } catch is DigestFolder.TargetChanged {
                return nil
            }
            state.pending = nil
            let clearDeletion =
                canRewrite && active.mayClearDeletion == true && state.isDeleted(day)
            if clearDeletion { state.undelete(day) }
            state.written(day: day, at: now, dayIsOver: now >= interval.end)
            do {
                if now < interval.end {
                    state.earlyInputs[day] = Self.earlyInputs(
                        sealed: result.sealed,
                        moments: moments,
                        transcripts: transcripts
                    )
                }
                try DigestStateFile.write(state, in: directory)
                if clearDeletion { try DigestStateFile.clearDeletion(day: day, in: directory) }
            } catch {
                throw DigestFailure.publishedWithoutStatus(
                    plain: folder.plainFolder != nil,
                    reason: String(describing: error)
                )
            }
            return result.url
        }
        guard let file else { return try retainedDigest(day: day) }
        published = true
        return .written(file)
    }

    private func retainedDigest(day: String) throws -> Outcome {
        guard folder.exists(day: day) else { throw DigestFailure.missingSealedDigest(day) }
        return .alreadyWritten(folder.fileURL(day: day))
    }

    private static func earlyInputs(
        sealed: Data,
        moments: [Moment],
        transcripts: [TranscriptRecord],
        prefix: DigestState.EarlyInputs? = nil
    ) -> DigestState.EarlyInputs {
        let screens = moments.prefix(prefix?.moments ?? moments.count)
        let speech = transcripts.sorted { ($0.id ?? 0) < ($1.id ?? 0) }
            .prefix(prefix?.transcripts ?? transcripts.count)
        var hash = SHA256()
        hash.update(data: sealed)
        for moment in screens {
            hash.update(data: Data(moment.id.uuidString.utf8))
        }
        for segment in speech {
            let start = segment.startedAt.timeIntervalSinceReferenceDate.bitPattern
            let end = segment.endedAt.timeIntervalSinceReferenceDate.bitPattern
            hash.update(data: Data("/\(segment.id ?? 0)/\(start)/\(end)".utf8))
        }
        return DigestState.EarlyInputs(
            moments: screens.count,
            transcripts: speech.count,
            fingerprint: Data(hash.finalize())
        )
    }
}
