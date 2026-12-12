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

    public func write(day: String, force: Bool = false) async throws -> Outcome {
        guard let interval = DigestDay.interval(of: day, in: folder.calendar) else {
            throw DigestFailure.notADay(day)
        }
        if !force, folder.exists(day: day) {
            return .alreadyWritten(folder.fileURL(day: day))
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
        let generation = try await generator.generate(DigestRequest.prompt(day: day, input: input))
        let sections: DigestSections
        do {
            sections = try DigestParser.sections(from: generation.text, day: day)
        } catch  where generation.stoppedAtLimit {
            throw DigestFailure.answerCutOff
        }
        let markdown = DigestMarkdown.render(sections) + "\n" + Self.note + "\n"
        return .written(try folder.write(markdown, day: day))
    }
}
