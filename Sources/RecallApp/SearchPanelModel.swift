import Foundation
import RecallKit
import SwiftUI

enum SearchPeriod: String, CaseIterable {
    case all = "Any time"
    case today = "Today"
    case yesterday = "Yesterday"
    case week = "Past week"
    case month = "Past month"

    func apply(to request: inout SearchRequest, now: Date = Date(), calendar: Calendar = .current) {
        request.until = nil
        switch self {
        case .all: request.since = nil
        case .today: request.since = calendar.startOfDay(for: now)
        case .yesterday:
            let today = calendar.startOfDay(for: now)
            request.since = calendar.date(byAdding: .day, value: -1, to: today)
            request.until = today
        case .week: request.since = calendar.date(byAdding: .day, value: -7, to: now)
        case .month: request.since = calendar.date(byAdding: .month, value: -1, to: now)
        }
    }
}

@MainActor
final class SearchPanelModel: ObservableObject {
    private var openWhenReady: SearchRequest?
    @Published var request = SearchRequest(query: "", limit: 40) {
        didSet {
            if oldValue != request { openWhenReady = nil }
        }
    }
    @Published var period = SearchPeriod.all {
        didSet { period.apply(to: &request) }
    }
    @Published private(set) var search: PanelSearch?
    @Published private(set) var openFailed = false
    @Published var paused = false
    @Published private(set) var systemAudioWarning: String?
    @Published var shortcutIssue: String?
    @Published var apps: [String] = []
    @Published var speakers: [String] = []
    @Published var selection = 0
    @Published var detail: SearchItem?
    @Published var focus = 0
    let marks = SearchSelectionModel()
    @Published private(set) var items: [SearchItem] = [] {
        didSet { marks.sync(items: items, scope: request) }
    }
    @Published private(set) var note: String?
    @Published private(set) var error: String?
    @Published private(set) var completed: SearchRequest?

    var loading: Bool { completed != request }

    var searchBy: SearchMode? {
        get { request.phrase ? nil : request.mode }
        set {
            request.mode = newValue ?? .keyword
            request.phrase = newValue == nil
        }
    }

    var filtered: Bool {
        period != .all || request.app != nil || request.speaker != nil
            || request.kind != .all || request.mode != .hybrid
    }

    var listTitle: String {
        if request.phrase { return "Phrase matches · Previews may omit words" }
        if !request.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Top matches · \(period.rawValue)"
        }
        if period == .all { return "Latest moments · Type to search all of your history" }
        return "Latest moments · \(period.rawValue)"
    }

    func update(_ state: MenuState, search: PanelSearch?) {
        let failed = state.openFailure != nil
        if openFailed != failed { openFailed = failed }
        if !failed, state.isDatabaseOpen, self.search == nil, let search {
            self.search = search
        }
        if paused != state.control.paused { paused = state.control.paused }
        let warning = state.systemAudioWarning
        if systemAudioWarning != warning { systemAudioWarning = warning }
    }

    func resetFilters() {
        period = .all
        request = SearchRequest(query: request.query, limit: 40)
    }

    func refresh(_ input: SearchRequest, using search: PanelSearch) async {
        guard completed != input else { return }
        do {
            if !input.query.isEmpty { try await Task.sleep(for: .milliseconds(130)) }
            let result = try await search.results(input)
            try Task.checkCancellation()
            accept(result, for: input)
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, input == request else { return }
            accept(SearchResponse(items: [], mode: input.mode), for: input)
            self.error = (error as? PanelSearchError)?.errorDescription ?? "Search unavailable."
        }
    }

    func accept(_ result: SearchResponse, for input: SearchRequest) {
        guard request == input else { return }
        items = result.items
        note = result.note
        error = nil
        selection = 0
        completed = input
        if openWhenReady == input {
            openWhenReady = nil
            detail = items.first
        }
    }

    func move(_ delta: Int) {
        guard !loading, !items.isEmpty else { return }
        selection = max(0, min(items.count - 1, selection + delta))
    }

    func open() {
        if loading {
            if !request.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                openWhenReady = request
            }
            return
        }
        guard items.indices.contains(selection) else { return }
        detail = items[selection]
    }

    func back() {
        openWhenReady = nil
        detail = nil
        focus += 1
    }
}
