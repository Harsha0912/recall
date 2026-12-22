import AppKit
import Combine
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
    @Published private(set) var settings: SettingsModel?
    private(set) var searchStarted = true

    var visibleTimeline: TimelineSession? { settings == nil ? timeline : nil }

    func showSettings(_ settings: SettingsModel, starting: Bool) {
        openWhenReady = nil
        timeline?.player.setReplayCovered(true)
        timeline?.player.pause()
        timeline?.player.mute()
        detailPlayer?.cancelSound()
        if detailPlayer?.playing == true { detailPlayer?.togglePlayback() }
        if starting { searchStarted = false }
        self.settings?.quickSearchShortcut?.cancel()
        self.settings = settings
    }

    func returnToSearch() {
        guard let settings else { return }
        settings.closePage()
        settings.quickSearchShortcut?.cancel()
        searchStarted = true
        self.settings = nil
        timeline?.player.setReplayCovered(false)
        visibleTimeline?.requestSelectionFrames?()
        returned = true
        focus += 1
    }

    var access: @MainActor () -> Bool = { false }
    struct CopyNotice: Equatable {
        let id = UUID()
        let text: String
        let worked: Bool
    }

    @Published private(set) var copied: CopyNotice?
    var clipboard: @MainActor () -> NSPasteboard = { .general }
    struct Waiting: Equatable {
        let request: SearchRequest
        let timeline: Bool
    }

    var openWhenReady: Waiting?
    private var queuedMoves = 0
    var returned = false
    @Published private(set) var attempt = 0
    private(set) var pictures: SearchPictures?
    let picturesChange = PassthroughSubject<Void, Never>()

    func showPictures(from context: CaptureContext) -> SearchPictures {
        if let pictures { return pictures }
        let made = SearchPictures(context: context) { [weak self] in self?.access() == true }
        made.changing = { [weak self] in self?.picturesChange.send() }
        pictures = made
        return made
    }

    func retry() {
        guard error != nil, !loading else { return }
        error = nil
        completed = nil
        attempt += 1
    }
    @Published var request = SearchRequest(query: "", limit: 40) {
        didSet {
            if oldValue != request {
                openWhenReady = nil
                queuedMoves = 0
                if error != nil {
                    error = nil
                    completed = nil
                }
                stopPage()
            }
        }
    }
    @Published var period = SearchPeriod.all {
        didSet { period.apply(to: &request) }
    }
    @Published private(set) var search: PanelSearch?
    @Published private(set) var historyUnavailable: String?
    var openFailed: Bool { historyUnavailable != nil }
    @Published var paused = false
    @Published private(set) var systemAudioWarning: String?
    private(set) var audioCapture = AudioCapture.unknown
    @Published var shortcutIssue: String?
    @Published var apps: [String] = []
    @Published var speakers: [String] = []
    @Published var selection = 0 {
        didSet {
            if oldValue != selection, detail == nil { copied = nil }
            selectionLostAt = nil
        }
    }
    static let selectionGrace: TimeInterval = 0.25
    var clock: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var selectionLostAt: TimeInterval?
    @Published var detail: SearchItem? {
        didSet { if oldValue?.rowKey != detail?.rowKey { copied = nil } }
    }
    weak var detailPlayer: MomentDetailModel? {
        willSet { if newValue !== detailPlayer { objectWillChange.send() } }
    }
    @Published var timeline: TimelineSession?
    @Published var focus = 0
    let marks = SearchSelectionModel()
    @Published private(set) var items: [SearchItem] = [] {
        didSet {
            marks.sync(items: items, scope: request)
            pictures?.keepOnly(items)
        }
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
    @Published private(set) var latestLoaded = 0
    @Published private(set) var latestFailed = false
    private var cursor: PanelCursor?
    private var session = 0
    private var demands = 0
    private var furthest = 0
    private var latestMark: LatestMark?
    private var counted: LatestMark?
    private var catchUp: CatchUp?
    private var lastRead: ContinuousClock.Instant?
    var screenPause: Duration = .seconds(3)
    private var version = 0
    private var deferred: Deferred?
    private var extended = false
    private static let lookahead = 15
    static let latestInterval: Duration = .seconds(1)

    private struct Deferred: Equatable {
        let mark: LatestMark?
        let selection: Int
        let height: CGFloat?
    }

    private struct CatchUp {
        let request: SearchRequest
        let mark: LatestMark?
        var rows: [SearchItem]
        var next: PanelCursor?
    }

    struct LatestWatch: Equatable {
        let request: SearchRequest
        let shown: Int
    }

    enum LatestOffer: Equatable {
        case arrivals(LatestArrivals)
        case top
        case loading(Int)
        case failed
    }

    var loading: Bool { completed != request }
    var showsOlderResults: Bool { loading && !items.isEmpty }

    static func isLatest(_ request: SearchRequest) -> Bool {
        !request.phrase && request.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var latestWatch: LatestWatch? {
        guard search != nil, !listCovered, let completed, completed == request,
            Self.isLatest(completed)
        else { return nil }
        return LatestWatch(request: completed, shown: shown)
    }

    private var watched: SearchRequest? {
        guard let completed, completed == request, Self.isLatest(completed), !listCovered,
            marks.phase == .idle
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
        if latestDemand != nil, latestLoaded > 0 { return .loading(latestLoaded) }
        if latestFailed { return .failed }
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

    var noMatchAdvice: String {
        var filters: [String] = []
        if period != .all { filters.append(period.rawValue) }
        if request.kind != .all { filters.append(request.kind.rawValue.capitalized) }
        if let app = request.app { filters.append(app) }
        if let speaker = request.speaker { filters.append(speaker) }
        if request.phrase { filters.append("Phrase") }
        guard !filters.isEmpty else { return note ?? "Try different or fewer words." }
        let advice =
            filters.count == 1
            ? "The \(filters[0]) filter is on. Try without it."
            : "These filters are on: \(filters.formatted(.list(type: .and))). Try without them."
        return [advice, note].compactMap { $0 }.joined(separator: " ")
    }

    var listTitle: String {
        if request.phrase { return "Phrase matches · Previews may omit words" }
        if onlyNearest { return "No close match · These are the nearest and may be unrelated" }
        if !request.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Top matches · \(period.rawValue)"
        }
        if period == .all { return "Latest moments · Type to search all of your history" }
        return "Latest moments · \(period.rawValue)"
    }

    func update(_ state: MenuState, search: PanelSearch?) {
        if historyUnavailable != state.historyUnavailable {
            historyUnavailable = state.historyUnavailable
        }
        if !openFailed, state.isDatabaseOpen, self.search == nil, let search {
            self.search = search
        }
        if paused != state.control.paused { paused = state.control.paused }
        audioCapture = AudioCapture(state)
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
        selection = max(0, min(items.count - 1, queuedMoves))
        queuedMoves = 0
        completed = input
        cursor = next
        hasMore = next != nil
        if let waiting = openWhenReady, waiting.request == input {
            openWhenReady = nil
            guard items.indices.contains(selection) else { return }
            let chosen = items[selection]
            if waiting.timeline { showMoment(chosen) } else { detail = chosen }
        }
    }

    func step(_ delta: Int) {
        guard let detail, detailPlayer?.sound != .asking, !loading, canStep(delta),
            items.indices.contains(selection), items[selection].rowKey == detail.rowKey
        else { return }
        move(delta)
        self.detail = items[selection]
    }

    func canStep(_ delta: Int) -> Bool {
        detail != nil && items.indices.contains(selection + delta)
    }

    var onlyNearest: Bool { note == SearchService.weakMatchNote && !items.isEmpty }

    struct Kept {
        let request: SearchRequest
        let period: SearchPeriod
    }

    var kept: Kept? {
        guard filtered || !request.query.isEmpty else { return nil }
        return Kept(request: request, period: period)
    }

    func resume(_ kept: Kept) {
        request = kept.request
        if kept.period != .all { period = kept.period }
    }

    func move(_ delta: Int) {
        if loading, !request.query.isEmpty { queuedMoves = max(0, queuedMoves + delta) }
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

    var listCovered: Bool {
        settings != nil || (search != nil && (detail != nil || timeline != nil))
    }

    func retryPage() {
        guard !listCovered else { return }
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
        page.extend(&rows)
        extended = true
        items = rows
        self.cursor = page.next
        hasMore = page.next != nil
        reachedRow(furthest)
    }

    func presented() {
        returned = false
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
        let version = self.version
        let seen = counted ?? latestMark
        let mark: LatestMark
        let fresh: LatestPage
        do {
            mark = try await search.latestMark(input)
            guard watched == input, self.session == session, self.version == version
            else { return }
            if mark != seen, mark.speech == seen?.speech {
                if mark.screen == nil, arrivals.count == 0 {
                    if counted == nil { latestMark = mark } else { counted = mark }
                    return
                }
                if mark.screen != nil, let lastRead, ContinuousClock.now - lastRead < screenPause {
                    return
                }
            }
            if mark == seen {
                let waiting = Deferred(
                    mark: mark,
                    selection: selection,
                    height: marks.viewportHeight
                )
                guard counted != nil, renewable == input, deferred != waiting else { return }
            }
            lastRead = .now
            fresh = try await search.latest(input, over: items)
            if try await keepsChosenRow(missingFrom: fresh.page, using: search, for: input) {
                guard !Task.isCancelled, self.session == session, self.version == version,
                    watched == input, latestDemand == nil, allowed()
                else { return }
                deferred = Deferred(
                    mark: mark,
                    selection: selection,
                    height: marks.viewportHeight
                )
                counted = mark
                if arrivals != fresh.arrivals { arrivals = fresh.arrivals }
                return
            }
        } catch {
            return
        }
        guard !Task.isCancelled, self.session == session, self.version == version,
            watched == input, latestDemand == nil, allowed()
        else { return }
        if renew(with: fresh.page, for: input, mark: mark) { return }
        counted = mark
        if arrivals != fresh.arrivals { arrivals = fresh.arrivals }
    }

    private func keepsChosenRow(
        missingFrom page: PanelPage,
        using search: PanelSearch,
        for input: SearchRequest
    ) async throws -> Bool {
        guard renewable == input, selection > 0, items.indices.contains(selection) else {
            return false
        }
        let row = selection
        let chosen = items[row]
        guard !page.items.contains(where: { $0.rowKey == chosen.rowKey }) else { return false }
        let checked = try await search.stillShown([chosen], with: [], for: input)
        return selection == row && items.indices.contains(row)
            && items[row].rowKey == chosen.rowKey && !checked.shown.isEmpty
    }

    private func lostSelection() -> Bool {
        guard let selectionLostAt, clock() - selectionLostAt < Self.selectionGrace else {
            return false
        }
        announce("That result just changed. Try again.", worked: false)
        return true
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
        if kept != nil, index == nil || hidden { selectionLostAt = clock() }
        return true
    }

    func requestLatest() {
        guard let offer = latestOffer else { return }
        if latestDemand != nil {
            if case .loading = offer { latestDemand = nil }
            return
        }
        demands += 1
        if latestLoaded != 0 { latestLoaded = 0 }
        latestDemand = demands
    }

    func showLatest(
        using search: PanelSearch,
        allowed: @MainActor () -> Bool = { true }
    ) async {
        guard let demand = latestDemand else { return }
        defer {
            if latestDemand == demand { latestDemand = nil }
        }
        guard let input = watched, allowed() else { return }
        let session = self.session
        let version = self.version
        if latestFailed { latestFailed = false }
        var state = catchUp.flatMap { $0.request == input ? $0 : nil }
        let resumed = marks.selection.isEmpty ? 0 : state?.rows.count ?? 0
        if latestLoaded != resumed { latestLoaded = resumed }
        do {
            while true {
                if marks.selection.isEmpty {
                    let mark = try await search.latestMark(input)
                    let page = try await search.page(input)
                    guard self.session == session, self.version == version, allowed(),
                        latestDemand == demand, !Task.isCancelled, watched == input
                    else { return }
                    guard marks.selection.isEmpty else { continue }
                    accept(
                        SearchResponse(items: page.items, mode: page.mode, note: page.note),
                        for: input,
                        next: page.next,
                        mark: mark
                    )
                    marks.scrollToTop()
                    return
                }
                if let ready = state, caughtUp(ready) {
                    let shown = items
                    let checked = try await search.stillShown(shown, with: ready.rows, for: input)
                    guard self.session == session, self.version == version, allowed(),
                        latestDemand == demand, !Task.isCancelled, watched == input
                    else { return }
                    guard !marks.selection.isEmpty, items == shown else { continue }
                    let joined = PanelSearch.merge(checked.rows, into: checked.shown)
                    furthest = 0
                    current(ready.mark)
                    marks.settle(items: checked.shown, scope: request)
                    items = joined
                    selection = 0
                    marks.scrollToTop()
                    return
                }
                if var known = state, let next = known.next {
                    let page = try await search.page(after: next)
                    guard self.session == session, self.version == version else { return }
                    page.extend(&known.rows)
                    known.next = page.next
                    state = known
                } else {
                    let mark = try await search.latestMark(input)
                    let page = try await search.page(input)
                    guard self.session == session, self.version == version else { return }
                    state = CatchUp(request: input, mark: mark, rows: page.items, next: page.next)
                }
                catchUp = state
                guard allowed(), latestDemand == demand, !Task.isCancelled, watched == input
                else { return }
                let loaded = state?.rows.count ?? 0
                if latestLoaded != loaded { latestLoaded = loaded }
            }
        } catch is CancellationError {
        } catch {
            guard self.session == session, self.version == version, latestDemand == demand
            else { return }
            latestFailed = true
        }
    }

    private func caughtUp(_ state: CatchUp) -> Bool {
        guard state.next != nil, let last = state.rows.last, let newest = items.first
        else { return true }
        return last.time <= newest.time
    }

    private func current(_ mark: LatestMark?) {
        version += 1
        latestMark = mark
        counted = nil
        deferred = nil
        catchUp = nil
        if latestFailed { latestFailed = false }
        if arrivals != LatestArrivals() { arrivals = LatestArrivals() }
    }

    private func stopPage() {
        session += 1
        if loadingMore { loadingMore = false }
        if pageError != nil { pageError = nil }
        if pageDemand != nil { pageDemand = nil }
        if latestDemand != nil { latestDemand = nil }
    }

    private func waitToOpen(timeline: Bool) {
        guard !request.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        openWhenReady = Waiting(request: request, timeline: timeline)
    }

    func openTimeline(at index: Int? = nil) {
        guard settings == nil, timeline == nil else { return }
        if let detail {
            showMoment(detail)
            return
        }
        guard !loading else {
            waitToOpen(timeline: true)
            return
        }
        if index == nil, !marks.selection.isEmpty, let search {
            if let chosen = marks.handoff(
                context: search.context,
                canAccess: { [weak self] _ in self?.access() == true }
            ) {
                showTimeline(chosen.items, canAccess: chosen.canAccess)
            }
            return
        }
        if index == nil, lostSelection() { return }
        let row = index ?? selection
        guard items.indices.contains(row) else { return }
        selection = row
        showMoment(items[row])
    }

    var showsDetail: Bool { settings == nil && timeline == nil && detail != nil }

    func canCopyText() -> Bool {
        guard showsDetail, access() else { return false }
        guard detailPlayer?.message == nil else {
            announce("This moment is no longer available", worked: false)
            return false
        }
        guard detailPlayer?.canShowDetails == true else {
            speak("Still opening. Try again.")
            return false
        }
        guard detailPlayer?.isSaved() == true else {
            announce("This moment is no longer available", worked: false)
            return false
        }
        return true
    }

    @discardableResult
    func copyText(at index: Int? = nil) -> Bool {
        guard detail == nil else {
            guard canCopyText(), let detail else { return false }
            return copy([detail])
        }
        guard settings == nil, timeline == nil, access(), !loading else { return false }
        let chosen: [SearchItem]
        if index == nil, !marks.selection.isEmpty {
            chosen = marks.selection.items(in: marks.rows).sorted { $0.time < $1.time }
        } else {
            if index == nil, lostSelection() { return false }
            let row = index ?? selection
            guard items.indices.contains(row) else { return false }
            chosen = [items[row]]
        }
        let saved = chosen.filter(isSaved)
        guard !saved.isEmpty else {
            announce("No longer available", worked: false)
            return false
        }
        return copy(saved)
    }

    private func isSaved(_ item: SearchItem) -> Bool {
        guard let database = search?.context.database else { return false }
        return TimelineEvidence.isSaved(item.source, database: database)
    }

    private func copy(_ chosen: [SearchItem]) -> Bool {
        let text = chosen.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !text.isEmpty else {
            announce("No text to copy", worked: false)
            return false
        }
        let board = clipboard()
        board.clearContents()
        guard board.setString(text, forType: .string) else {
            announce("Couldn’t copy. Try again.", worked: false)
            return false
        }
        announce(
            chosen.count == 1 ? "Copied text" : "Copied text from \(chosen.count) moments",
            worked: true
        )
        return true
    }

    private func announce(_ text: String, worked: Bool) {
        let notice = CopyNotice(text: text, worked: worked)
        copied = notice
        speak(text)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if self?.copied == notice { self?.copied = nil }
        }
    }

    private func speak(_ text: String) {
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    var place: String {
        if let settings { return settings.page == nil ? "settings" : "settings page" }
        if let timeline {
            return
                "timeline \(ObjectIdentifier(timeline).hashValue) \(timeline.player.sound == .asking)"
        }
        if detail != nil { return "detail \(detailPlayer?.sound == .asking)" }
        return "list"
    }

    func open() {
        guard detail == nil, timeline == nil else { return }
        if loading {
            waitToOpen(timeline: false)
            return
        }
        guard !lostSelection() else { return }
        guard items.indices.contains(selection) else { return }
        detail = items[selection]
    }

    func back() {
        openWhenReady = nil
        timeline?.player.stop()
        timeline = nil
        detail = nil
        returned = true
        focus += 1
    }
}

extension SearchItem {
    var text: String {
        switch source {
        case .screen(let moment): moment.text
        case .audio(let record): record.text
        }
    }
}
