import Foundation
import RecallCore
import RecallKit
import RecallServer
import RecallStorage

struct PanelSearch: Sendable {
    let context: CaptureContext
    let offloaded: OffloadedMedia?
    private let search: ServiceSearch

    init(context: CaptureContext, search: ServiceSearch, offloaded: OffloadedMedia? = nil) {
        self.context = context
        self.offloaded = offloaded
        self.search = search
    }

    func results(_ request: RecallKit.SearchRequest) async throws -> RecallKit.SearchResponse {
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            var request = request
            let last = request.query.split(whereSeparator: \.isWhitespace).last
            request.matchLastWordPrefix =
                (last?.count ?? 0) >= 2
                && request.query.last.map { $0.isLetter || $0.isNumber } == true
            request.query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
            request.limit = min(max(request.limit, 1), 100)
            do {
                if request.query.isEmpty && !request.phrase {
                    return try recent(request)
                }
                var answer = try await search.localSearch(request)
                answer.items = Self.groupSpeech(answer.items)
                if let note = answer.note, note != SearchService.weakMatchNote {
                    if answer.mode == .keyword {
                        answer.note = "Showing keyword matches. Meaning search is unavailable."
                    } else {
                        answer.note =
                            "Meaning search is still indexing. Try keyword search for recorded text."
                    }
                }
                return answer
            } catch is CancellationError {
                throw CancellationError()
            } catch is SearchError {
                throw PanelSearchError.meaningUnavailable
            } catch {
                throw PanelSearchError.unavailable
            }
        }
        return try await withTaskCancellationHandler {
            let answer = try await task.value
            try Task.checkCancellation()
            return answer
        } onCancel: {
            task.cancel()
        }
    }

    func filters() async throws -> (apps: [String], speakers: [String]) {
        try Task.checkCancellation()
        let task = Task.detached(priority: .utility) {
            do {
                try Task.checkCancellation()
                let apps = try context.database.moments.appNames(limit: 100)
                try Task.checkCancellation()
                let speakers = try context.database.transcripts.speakerNames(limit: 100)
                return (apps: apps, speakers: speakers)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw PanelSearchError.unavailable
            }
        }
        return try await withTaskCancellationHandler {
            let answer = try await task.value
            try Task.checkCancellation()
            return answer
        } onCancel: {
            task.cancel()
        }
    }

    private func recent(_ request: RecallKit.SearchRequest) throws -> RecallKit.SearchResponse {
        let end = request.until ?? Date()
        let start = request.since ?? .distantPast
        guard start < end else {
            return RecallKit.SearchResponse(items: [], mode: .keyword)
        }
        let candidates = request.limit * 3
        var items: [SearchItem] = []
        let screens =
            request.kind == .screen
            || (request.kind == .all && (request.speaker == nil || request.app != nil))
        let audio =
            request.kind == .audio
            || (request.kind == .all && (request.app == nil || request.speaker != nil))
        if screens {
            let moments = try context.database.moments.recentMoments(
                from: start,
                to: end,
                app: request.app,
                limit: candidates
            )
            items += moments.map {
                SearchItem(source: .screen($0), snippet: snippet($0.text), score: 0, foundBy: [])
            }
        }
        try Task.checkCancellation()
        if audio {
            let records = try context.database.transcripts.segments(
                from: start,
                to: end,
                speaker: request.speaker,
                limit: candidates,
                newestFirst: true,
                withTextOnly: true
            )
            items += records.filter { $0.startedAt >= start && $0.startedAt < end }.map {
                SearchItem(source: .audio($0), snippet: snippet($0.text), score: 0, foundBy: [])
            }
        }
        try Task.checkCancellation()
        let ranked = items.sorted { $0.time > $1.time }
        return RecallKit.SearchResponse(
            items: Array(Self.groupSpeech(Diversify.apply(ranked)).prefix(request.limit)),
            mode: .keyword
        )
    }

    private struct SpeechKey: Hashable {
        let stream: AudioStream
        let speaker: String?
        let text: String
    }

    private static func groupSpeech(_ ranked: [SearchItem]) -> [SearchItem] {
        var first: [SpeechKey: Int] = [:]
        var result: [SearchItem] = []
        for item in ranked {
            if case .audio(let record) = item.source {
                let words = record.text.split(whereSeparator: \.isWhitespace)
                if words.count >= 4 {
                    let key = SpeechKey(
                        stream: record.stream,
                        speaker: record.speaker,
                        text: words.joined(separator: " ").lowercased()
                    )
                    if let index = first[key] {
                        result[index].similar += item.similar + 1
                        continue
                    }
                    first[key] = result.count
                }
            }
            result.append(item)
        }
        return result
    }

    private func snippet(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > 160 ? String(text.prefix(160)) + "…" : text
    }
}

enum PanelSearchError: LocalizedError {
    case meaningUnavailable
    case unavailable

    var errorDescription: String? {
        switch self {
        case .meaningUnavailable:
            "Meaning search is unavailable. Try keyword search while the index gets ready."
        case .unavailable:
            "Recall could not read search results. Try again."
        }
    }
}
