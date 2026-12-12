import Foundation

public enum DigestParser {
    static let summaryLimit = 1_200
    static let itemLimit = 300
    static let listLimit = 6

    public static func sections(from text: String, day: String) throws -> DigestSections {
        let body = jsonObject(in: text)
        guard let body else {
            throw DigestFailure.unreadableAnswer(text.isEmpty ? "it was empty" : "it was not JSON")
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: Data(body.utf8))
        } catch {
            throw DigestFailure.unreadableAnswer("its JSON was cut off or broken")
        }
        guard let fields = object as? [String: Any] else {
            throw DigestFailure.unreadableAnswer("it was not a JSON object")
        }
        let projects = (fields["projects"] as? [Any] ?? []).prefix(listLimit).compactMap {
            item -> DigestSections.Project? in
            guard let project = item as? [String: Any],
                let name = clean(project["name"] as? String, limit: itemLimit)
            else { return nil }
            return DigestSections.Project(name: name, notes: list(project["notes"]))
        }
        let sections = DigestSections(
            day: day,
            summary: clean(fields["summary"] as? String, limit: summaryLimit) ?? "",
            projects: Array(projects),
            conversations: list(fields["conversations"]),
            openLoops: list(fields["openLoops"])
        )
        guard !sections.summary.isEmpty || !sections.projects.isEmpty else {
            throw DigestFailure.unreadableAnswer("it had no summary and no projects")
        }
        return sections
    }

    private static func jsonObject(in text: String) -> String? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<think>"), let thought = trimmed.range(of: "</think>") {
            trimmed = String(trimmed[thought.upperBound...])
        }
        guard let start = trimmed.firstIndex(of: "{") else { return nil }
        guard let end = trimmed.lastIndex(of: "}"), start < end else {
            return String(trimmed[start...])
        }
        return String(trimmed[start...end])
    }

    private static func list(_ value: Any?) -> [String] {
        (value as? [Any] ?? []).compactMap { clean($0 as? String, limit: itemLimit) }
            .prefix(listLimit).map { $0 }
    }

    private static func clean(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let flat = TerminalText.clean(text)
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let headingSafe = flat.drop(while: { $0 == "#" || $0 == " " })
        guard !headingSafe.isEmpty else { return nil }
        let kept = String(headingSafe)
        return kept.count > limit ? String(kept.prefix(limit - 1)) + "…" : kept
    }
}

public enum DigestFailure: Error, Equatable, CustomStringConvertible {
    case unreadableAnswer(String)
    case answerCutOff
    case modelMissing
    case workerMissing
    case worker(String)
    case notADay(String)
    case noKey
    case stopped
    case deletedMeanwhile(String)
    case dayDeleted(String)
    case stateUnreadable(String)
    case stateNotSaved(String)
    case busy
    case notEnoughSpace(needed: Int64, free: Int64)
    case dayNotOver(String)

    public var description: String {
        switch self {
        case .unreadableAnswer(let why):
            "The model's answer could not be used: \(why). No file was written."
        case .answerCutOff:
            "The model's answer was cut off before it finished. No file was written."
        case .modelMissing:
            "The digest model is not downloaded yet."
        case .workerMissing:
            "recall-digest-worker is missing next to this program, so the model cannot run."
        case .worker(let message):
            "The model process failed: \(message)."
        case .notADay(let day):
            "\(day) is not a day. Write it like 2026-11-28."
        case .noKey:
            "The media key that encrypts digests is not available."
        case .stopped:
            "The digest was stopped before the model ran."
        case .deletedMeanwhile(let day):
            "You deleted recordings from \(day) while its digest was written, so it was dropped."
        case .dayDeleted(let day):
            "You deleted recordings from \(day), so Recall writes no digest for it unless you "
                + "run `recall digest --day \(day) --force`."
        case .stateUnreadable(let reason):
            "\(DigestStateFile.fileName) cannot be read (\(reason)). Recall writes no digest "
                + "until you fix or delete that file."
        case .stateNotSaved(let reason):
            "\(DigestStateFile.fileName) cannot be saved (\(reason)), so no digest is written."
        case .busy:
            "Another Recall program is already running the digest model."
        case .notEnoughSpace(let needed, let free):
            "The model download needs \(needed / 1_000_000_000) GB free, and the disk has "
                + "\(free / 1_000_000_000) GB."
        case .dayNotOver(let day):
            "\(day) is not over yet. Add --force to write a digest of it so far."
        }
    }
}
