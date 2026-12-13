import Foundation
import RecallDigest
import RecallStorage

public struct DigestWriter: Sendable {
    public enum Outcome: Equatable, Sendable {
        case written(URL)
        case alreadyWritten(URL)
        case nothingRecorded
    }

    public static let note =
        "Written on this Mac by a local model from the day's window titles and transcripts. "
        + "A model can state things that are wrong: check the moments before you rely on it."

    private let database: RecallDatabase
    private let folder: DigestFolder
    private let generator: any DigestGenerating

    public init(database: RecallDatabase, folder: DigestFolder, generator: any DigestGenerating) {
        self.database = database
        self.folder = folder
        self.generator = generator
    }

    private var dataDirectory: URL { folder.url.deletingLastPathComponent() }

    public func writeFromCommand(day: String, force: Bool) async throws -> Outcome {
        let control = RecordingControl(dataDirectory: dataDirectory)
        let shouldStop: @Sendable () -> Bool = {
            (try? control.read().callMode) ?? true
        }
        let watcher = Task {
            while !Task.isCancelled {
                if shouldStop() {
                    await generator.stop()
                    return
                }
                try await Task.sleep(for: .seconds(1))
            }
        }
        defer { watcher.cancel() }
        return try await write(day: day, force: force, byHand: force, shouldStop: shouldStop)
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
        if !force, folder.exists(day: day) {
            return .alreadyWritten(folder.fileURL(day: day))
        }
        let initial = try DigestStateFile.read(in: dataDirectory)
        let canRewrite = byHand && force
        if !canRewrite, initial.isDeleted(day) {
            throw DigestFailure.dayDeleted(day)
        }
        let moments = try database.moments.moments(from: interval.start, to: interval.end)
        let speech = try database.transcripts.segments(
            from: interval.start,
            to: interval.end,
            withTextOnly: true
        )
        .map { DigestInput.Speech(time: $0.startedAt, speaker: $0.speaker, text: $0.text) }
        guard !moments.isEmpty || !speech.isEmpty else {
            return .nothingRecorded
        }
        let input = DigestInput.text(for: moments, speech: speech, calendar: folder.calendar)
        guard !shouldStop() else { throw DigestFailure.stopped }
        let generation = try await generator.generate(DigestRequest.prompt(day: day, input: input))
        guard !shouldStop() else { throw DigestFailure.stopped }
        let sections: DigestSections
        do {
            sections = try DigestParser.sections(from: generation.text, day: day)
        } catch  where generation.stoppedAtLimit {
            throw DigestFailure.answerCutOff
        }
        let markdown = DigestMarkdown.render(sections) + "\n" + Self.note + "\n"
        let directory = dataDirectory
        let file = try DigestStateFile.locked(in: directory) {
            guard !shouldStop() else { throw DigestFailure.stopped }
            var state = try DigestStateFile.read(in: directory)
            guard state.deletionIDs[day] == initial.deletionIDs[day],
                !state.isDeleted(day) || (canRewrite && initial.isDeleted(day))
            else {
                throw DigestFailure.deletedMeanwhile(day)
            }
            let file = try folder.write(markdown, day: day)
            state.undelete(day)
            state.written(day: day, at: now, dayIsOver: now >= interval.end)
            do {
                try DigestStateFile.write(state, in: directory)
            } catch {
                throw DigestFailure.stateNotSaved(String(describing: error))
            }
            return file
        }
        return .written(file)
    }
}
