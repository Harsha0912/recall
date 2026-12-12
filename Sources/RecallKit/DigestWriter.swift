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
        if !byHand, try DigestStateFile.read(in: dataDirectory).isDeleted(day) {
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
            var state = try DigestStateFile.read(in: directory)
            if state.isDeleted(day), !byHand {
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
