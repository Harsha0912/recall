import Foundation
import RecallKit
import RecallStorage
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
            if oldValue != request {
                openWhenReady = nil
                stopPage()
            }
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
    @Published var timeline: TimelineSession?
    @Published var focus = 0
    let marks = SearchSelectionModel()
    @Published private(set) var items: [SearchItem] = [] {
        didSet { marks.sync(items: items, scope: request) }
    }
    @Published private(set) var note: String?
    @Published private(set) var error: String?
    @Published private(set) var completed: SearchRequest?
    @Published private(set) var hasMore = false
    @Published private(set) var loadingMore = false
    @Published private(set) var pageError: String?
    @Published private(set) var pageDemand: Int?
    @Published private(set) var shown = 0
    @Published private(set) var arrivals = LatestArrivals()
    @Published private(set) var latestDemand: Int?
    private var cursor: PanelCursor?
    private var session = 0
    private var demands = 0
    private var furthest = 0
    private var latestMark: LatestMark?
    private var counted: LatestMark?
    private var deferred: Deferred?
    private var extended = false
    private static let lookahead = 15
    static let latestInterval: Duration = .seconds(1)

    private struct Deferred: Equatable {
        let mark: LatestMark?
        let selection: Int
        let height: CGFloat?
    }

    struct LatestWatch: Equatable {
        let request: SearchRequest
        let shown: Int
    }

    enum LatestOffer: Equatable {
        case arrivals(LatestArrivals)
        case top
    }

    var loading: Bool { completed != request }

    static func isLatest(_ request: SearchRequest) -> Bool {
        !request.phrase && request.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var latestWatch: LatestWatch? {
        guard search != nil, detail == nil, timeline == nil, let completed, completed == request,
            Self.isLatest(completed)
        else { return nil }
        return LatestWatch(request: completed, shown: shown)
    }

    private var watched: SearchRequest? {
        guard let completed, completed == request, Self.isLatest(completed), detail == nil,
            timeline == nil, marks.phase == .idle
        else { return nil }
        return completed
    }

    private var renewable: SearchRequest? {
        guard let input = watched, latestDemand == nil, !extended, !loadingMore,
            pageDemand == nil, marks.selection.isEmpty, (marks.viewport ?? 0) < 1
        else { return nil }
        return input
    }

    var latestOffer: LatestOffer? {
        guard watched != nil, !items.isEmpty else { return nil }
        if arrivals.count > 0 { return .arrivals(arrivals) }
        return marks.away ? .top : nil
    }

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
            let mark = Self.isLatest(input) ? try? await search.latestMark(input) : nil
            let page = try await search.page(input)
            try Task.checkCancellation()
            accept(
                SearchResponse(items: page.items, mode: page.mode, note: page.note),
                for: input,
                next: page.next,
                mark: mark
            )
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, input == request else { return }
            accept(SearchResponse(items: [], mode: input.mode), for: input)
            self.error = (error as? PanelSearchError)?.errorDescription ?? "Search unavailable."
        }
    }

    func accept(
        _ result: SearchResponse,
        for input: SearchRequest,
        next: PanelCursor? = nil,
        mark: LatestMark? = nil
    ) {
        guard request == input else { return }
        stopPage()
        furthest = 0
        current(mark)
        extended = false
        items = result.items
        note = result.note
        error = nil
        selection = 0
        completed = input
        cursor = next
        hasMore = next != nil
        if openWhenReady == input {
            openWhenReady = nil
            detail = items.first
        }
    }

    func move(_ delta: Int) {
        guard !loading, !items.isEmpty else { return }
        selection = max(0, min(items.count - 1, selection + delta))
        reachedRow(selection)
    }

    func reachedRow(_ index: Int) {
        furthest = max(furthest, index)
        guard cursor != nil, !loading, pageDemand == nil, !loadingMore, pageError == nil,
            furthest >= items.count - Self.lookahead
        else { return }
        demands += 1
        pageDemand = demands
    }

    func retryPage() {
        pageError = nil
        reachedRow(items.count)
    }

    func loadMore(using search: PanelSearch, allowed: @MainActor () -> Bool = { true }) async {
        guard pageDemand != nil, !loadingMore, let cursor else { return }
        guard allowed() else {
            pageDemand = nil
            return
        }
        let session = self.session
        loadingMore = true
        var page: PanelPage?
        var failure: String?
        do {
            page = try await search.page(after: cursor)
        } catch is CancellationError {
        } catch {
            failure = (error as? PanelSearchError)?.errorDescription ?? "Search unavailable."
        }
        guard self.session == session else { return }
        loadingMore = false
        pageDemand = nil
        guard !Task.isCancelled else { return }
        if let failure {
            pageError = failure
            return
        }
        guard let page, allowed() else { return }
        var rows = items
        for (key, added) in page.similar {
            if let index = rows.firstIndex(where: { $0.rowKey == key }) {
                rows[index].similar += added
            }
        }
        rows += page.items
        extended = true
        items = rows
        self.cursor = page.next
        hasMore = page.next != nil
        reachedRow(furthest)
    }

    func presented() {
        shown += 1
    }

    func watchLatest(
        using search: PanelSearch,
        every interval: Duration = SearchPanelModel.latestInterval,
        allowed: @escaping @MainActor () -> Bool = { true }
    ) async {
        while !Task.isCancelled {
            if allowed() { await renewLatest(using: search, allowed: allowed) }
            do {
                try await Task.sleep(for: interval, tolerance: interval / 4)
            } catch {
                return
            }
        }
    }

    func renewLatest(
        using search: PanelSearch,
        allowed: @MainActor () -> Bool = { true }
    ) async {
        guard let input = watched, latestDemand == nil else { return }
        let session = self.session
        let seen = counted ?? latestMark
        let mark: LatestMark
        let fresh: LatestPage
        do {
            mark = try await search.latestMark(input, after: seen)
            guard watched == input, self.session == session else { return }
            if mark == seen {
                let waiting = Deferred(
                    mark: mark,
                    selection: selection,
                    height: marks.viewportHeight
                )
                guard counted != nil, renewable == input, deferred != waiting else { return }
            }
            fresh = try await search.latest(input, over: items)
        } catch {
            return
        }
        guard !Task.isCancelled, self.session == session, watched == input, latestDemand == nil,
            allowed()
        else { return }
        if renew(with: fresh.page, for: input, mark: mark) { return }
        counted = mark
        if arrivals != fresh.arrivals { arrivals = fresh.arrivals }
    }

    @discardableResult
    func renew(
        with page: PanelPage,
        for input: SearchRequest,
        mark: LatestMark?
    ) -> Bool {
        guard renewable == input else { return false }
        let kept = items.indices.contains(selection) ? items[selection].rowKey : nil
        let index = kept.flatMap { key in page.items.firstIndex { $0.rowKey == key } }
        let hidden =
            index.map { moved in
                guard moved != selection, let height = marks.viewportHeight else { return false }
                return SearchRowLayout().frame(moved, width: 0).maxY > height
            } ?? false
        if hidden, selection > 0 {
            deferred = Deferred(mark: mark, selection: selection, height: marks.viewportHeight)
            return false
        }
        current(mark)
        items = page.items
        note = page.note
        error = nil
        cursor = page.next
        hasMore = page.next != nil
        selection = hidden ? 0 : index ?? min(selection, max(items.count - 1, 0))
        furthest = selection
        return true
    }

    func requestLatest() {
        guard latestOffer != nil, latestDemand == nil else { return }
        demands += 1
        latestDemand = demands
    }

    func showLatest(
        using search: PanelSearch,
        allowed: @MainActor () -> Bool = { true }
    ) async {
        guard latestDemand != nil else { return }
        guard let input = watched, allowed() else {
            latestDemand = nil
            return
        }
        let session = self.session
        let keeping = !marks.selection.isEmpty
        let count = items.count
        var mark: LatestMark?
        var page: PanelPage?
        var joined: LatestJoin?
        do {
            mark = try await search.latestMark(input, after: counted ?? latestMark)
            if keeping {
                joined = try await search.join(input, onto: items)
            } else {
                page = try await search.page(input)
            }
        } catch {
        }
        guard self.session == session else { return }
        latestDemand = nil
        guard !Task.isCancelled, watched == input, keeping != marks.selection.isEmpty,
            !keeping || items.count == count, allowed()
        else { return }
        if let page {
            accept(
                SearchResponse(items: page.items, mode: page.mode, note: page.note),
                for: input,
                next: page.next,
                mark: mark
            )
        } else if let joined {
            stopPage()
            furthest = 0
            current(mark)
            items = joined.items
            if !joined.keepsOlder {
                cursor = joined.next
                hasMore = joined.next != nil
            }
            selection = 0
        } else {
            return
        }
        marks.scrollToTop()
    }

    private func current(_ mark: LatestMark?) {
        latestMark = mark
        counted = nil
        deferred = nil
        if arrivals != LatestArrivals() { arrivals = LatestArrivals() }
    }

    private func stopPage() {
        session += 1
        if loadingMore { loadingMore = false }
        if pageError != nil { pageError = nil }
        if pageDemand != nil { pageDemand = nil }
        if latestDemand != nil { latestDemand = nil }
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
        timeline?.player.stop()
        timeline = nil
        detail = nil
        focus += 1
    }
}
