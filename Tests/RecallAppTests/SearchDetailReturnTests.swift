import AppKit
import Foundation
import RecallKit
import SwiftUI
import Testing

@testable import RecallApp

@MainActor
private func lookup<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
    if let match = view as? View { return match }
    for child in view.subviews {
        if let match = lookup(type, in: child) { return match }
    }
    return nil
}

@MainActor
private func everyRowHost(in view: NSView) -> [NSHostingView<SearchPanelRow>] {
    var found: [NSHostingView<SearchPanelRow>] = []
    if let host = view as? NSHostingView<SearchPanelRow> { found.append(host) }
    for child in view.subviews { found += everyRowHost(in: child) }
    return found
}

@MainActor
private func exposes(_ identifier: String, in element: Any, depth: Int = 0) -> Bool {
    guard depth < 32, let node = element as? NSAccessibilityProtocol else { return false }
    if node.accessibilityIdentifier() == identifier { return true }
    if element is SearchRowsView { return false }
    return (node.accessibilityChildren() ?? []).contains {
        exposes(identifier, in: $0, depth: depth + 1)
    }
}

private struct Held {
    weak var view: NSView?

    init(_ view: NSView) { self.view = view }
}

private func percentile(_ values: [Double], _ fraction: Double) -> Double {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return 0 }
    let index = Int((Double(sorted.count - 1) * fraction).rounded(.up))
    return sorted[min(sorted.count - 1, index)]
}

extension SearchDragTests {
    private func returnLayout(_ stage: PagedStage) async throws {
        try await stage.settle()
        for _ in 0..<4 {
            stage.window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func returnHit(_ stage: PagedStage, row: Int) throws -> NSView? {
        let host = try #require(stage.window.contentView)
        let point = stage.point(row: row)
        return host.hitTest(host.superview?.convert(point, from: nil) ?? point)
    }

    private func layoutCost(_ host: NSView, after action: () -> Bool, spins: Int = 12) async throws
        -> (Double, Double)
    {
        let clock = ContinuousClock()
        var first = Duration.zero
        var total = Duration.zero
        for spin in 0..<spins {
            let start = clock.now
            if spin == 0 { try #require(action()) }
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            let cost = start.duration(to: clock.now)
            if spin == 0 { first = cost }
            total += cost
            try await Task.sleep(for: .milliseconds(4))
        }
        func milliseconds(_ value: Duration) -> Double {
            Double(value.components.seconds) * 1_000
                + Double(value.components.attoseconds) / 1_000_000_000_000_000
        }
        return (milliseconds(first), milliseconds(total))
    }

    @Test(.timeLimit(.minutes(1)))
    func coveredPagingCannotReceiveFocusOrTriggerARequest() async throws {
        let stage = try await PagedStage(hosted: true)
        defer { stage.close() }
        try await returnLayout(stage)
        let model = stage.model
        try #require(model.hasMore)
        try #require(model.pageDemand == nil)
        let footer = try #require(lookup(NSHostingView<AnyView>.self, in: stage.rows))
        try #require(!footer.isHiddenOrHasHiddenAncestor)
        try stage.send(.leftMouseDown, at: stage.point(row: 2))
        try stage.send(.leftMouseDragged, at: stage.point(row: 4))
        try #require(stage.marks.isDragging)
        let marked = stage.marks.selection
        model.open()
        try #require(model.detail != nil)
        try await returnLayout(stage)
        #expect(stage.marks.phase == .idle)
        #expect(footer.isHiddenOrHasHiddenAncestor)
        model.retryPage()
        #expect(model.pageDemand == nil)
        #expect(stage.marks.selection == marked)
        model.back()
        try await returnLayout(stage)
        #expect(!footer.isHiddenOrHasHiddenAncestor)
        try #require(model.pageDemand == nil)
        model.retryPage()
        #expect(model.pageDemand != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func coveredListIgnoresScrollInputUntilBack() async throws {
        let stage = try await PagedStage(hosted: true)
        defer { stage.close() }
        try await returnLayout(stage)
        let scroll = try #require(stage.rows.enclosingScrollView)
        let shell = try #require(scroll.superview)
        let point = shell.convert(stage.point(row: 3), from: nil)
        try #require(scroll.hitTest(point) === stage.rows)
        let wheel = try #require(
            CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 1,
                wheel1: -96,
                wheel2: 0,
                wheel3: 0
            )
        )
        let event = try #require(NSEvent(cgEvent: wheel))
        let offset = stage.offset
        stage.model.selection = 2
        try #require(stage.panel.handle(36))
        try #require(stage.model.detail != nil)
        try await returnLayout(stage)
        let target = try returnHit(stage, row: 3)
        let listReceivesHit = target.map { $0 === scroll || $0.isDescendant(of: scroll) } ?? false
        #expect(!listReceivesHit)
        let directHit = scroll.hitTest(point) != nil
        #expect(!directHit)
        scroll.scrollWheel(with: event)
        try await returnLayout(stage)
        #expect(stage.offset == offset)
        try #require(stage.panel.handle(53))
        try await returnLayout(stage)
        #expect(stage.offset == offset)
        #expect(scroll.hitTest(point) === stage.rows)
        stage.scroll(to: offset + 96)
        try await returnLayout(stage)
        #expect(stage.offset > offset)
    }

    @Test(.timeLimit(.minutes(1)))
    func coveredRowsRejectRetainedAccessibilityActions() async throws {
        let stage = try await PagedStage(hosted: true)
        defer { stage.close() }
        let model = stage.model
        let rows = stage.rows
        try await returnLayout(stage)
        let children = try #require(rows.accessibilityChildren()).compactMap {
            $0 as? SearchRowElement
        }
        try #require(children.count > 6)
        let row = children[3]
        let actions = try #require(row.accessibilityCustomActions())
        let at = stage.window.convertPoint(toScreen: stage.point(row: 3))
        try #require(rows.accessibilityHitTest(at) as? SearchRowElement === row)
        try #require(row.isAccessibilityElement())
        try #require(row.accessibilityLabel() != nil)
        try #require(actions.count == 4)
        try #require(children[1].accessibilityPerformPress())
        try #require(model.detail == model.items[1])
        try await returnLayout(stage)
        let saved = stage.marks.selection
        let listIsExposed = rows.isAccessibilityElement()
        #expect(!listIsExposed)
        let childCount = rows.accessibilityChildren()?.count ?? 0
        #expect(childCount == 0)
        let visibleCount = rows.accessibilityVisibleChildren()?.count ?? 0
        #expect(visibleCount == 0)
        let selectedCount = rows.accessibilitySelectedChildren()?.count ?? 0
        #expect(selectedCount == 0)
        let hasTarget = rows.accessibilityHitTest(at) != nil
        #expect(!hasTarget)
        #expect(!row.isAccessibilityElement())
        #expect(row.accessibilityLabel() == nil)
        #expect(row.accessibilityFrame() == .zero)
        #expect(row.accessibilityCustomActions()?.isEmpty != false)
        row.setAccessibilitySelected(true)
        #expect(stage.marks.selection == saved)
        rows.setAccessibilitySelectedChildren([children[6]])
        #expect(stage.marks.selection == saved)
        for action in actions { #expect(action.handler?() == false) }
        #expect(stage.marks.selection == saved)
        #expect(!row.accessibilityPerformPress())
        #expect(model.detail == model.items[1])
        #expect(model.selection == 1)
        #expect(stage.panel.handle(53))
        try await returnLayout(stage)
        try #require(rows.isAccessibilityElement())
        let returned = try #require(rows.accessibilityChildren()).compactMap {
            $0 as? SearchRowElement
        }
        try #require(returned.count > 3)
        #expect(returned[3].accessibilityPerformPress())
        #expect(model.detail == model.items[3])
    }

    @Test(.timeLimit(.minutes(2)))
    func backFromAMomentReturnsToTheSameListScrollAndFocus() async throws {
        let stage = try await PagedStage(hosted: true)
        defer { stage.close() }
        let model = stage.model
        let host = try #require(stage.window.contentView)
        try await stage.settle()
        for _ in 0..<2 where model.hasMore {
            stage.scroll(to: stage.limit)
            try await stage.settle()
            try await stage.load()
        }
        try #require(model.items.count > 70)
        stage.scroll(to: 50 * stage.rows.layout.stride)
        try await returnLayout(stage)
        let offset = stage.offset
        let row = Int((offset / stage.rows.layout.stride).rounded(.up)) + 2
        for _ in 0..<40 where !(stage.window.firstResponder is NSTextView) {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
        let focusedBySearch = stage.window.firstResponder is NSTextView
        if !focusedBySearch {
            let field = try #require(lookup(NSTextField.self, in: host))
            try #require(stage.window.makeFirstResponder(field))
        }
        try #require(stage.window.firstResponder is NSTextView)
        let exposed = exposes("recall.search.results", in: host)
        let marked = stage.marks.selection

        try stage.send(.leftMouseDown, at: stage.point(row: row))
        try stage.send(.leftMouseUp, at: stage.point(row: row))
        #expect(model.selection == row)
        #expect(model.detail == model.items[row])
        try await returnLayout(stage)
        #expect(!(stage.window.firstResponder is NSTextView))
        for probe in [row - 1, row, row + 1] {
            let target = try returnHit(stage, row: probe)
            #expect(target.map { $0 === stage.rows || $0.isDescendant(of: stage.rows) } != true)
        }
        if exposed { #expect(!exposes("recall.search.results", in: host)) }
        #expect(model.request.query.isEmpty)

        #expect(stage.panel.handle(53))
        #expect(model.detail == nil)
        try await returnLayout(stage)
        #expect(lookup(SearchRowsView.self, in: host) === stage.rows)
        #expect(stage.offset == offset)
        #expect(model.selection == row)
        #expect(stage.marks.selection == marked)
        #expect(try returnHit(stage, row: row) === stage.rows)
        if exposed { #expect(exposes("recall.search.results", in: host)) }
        for _ in 0..<40 where !(stage.window.firstResponder is NSTextView) {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(stage.window.firstResponder is NSTextView)
    }

    @Test(.timeLimit(.minutes(2)))
    func aSearchChangedBehindAMomentShowsItsOwnRowsFromTheTopOnBack() async throws {
        let stage = try await PagedStage(hosted: true)
        defer { stage.close() }
        let model = stage.model
        let host = try #require(stage.window.contentView)
        try await stage.settle()
        stage.scroll(to: 20 * stage.rows.layout.stride)
        try await returnLayout(stage)
        model.selection = 22
        model.open()
        try #require(model.detail != nil)
        try await returnLayout(stage)
        let before = model.items.map(\.rowKey)

        model.request.query = "forecast"
        for _ in 0..<400 where model.loading {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!model.loading)
        try #require(!model.items.isEmpty)
        #expect(model.items.map(\.rowKey) != before)
        model.back()
        try await returnLayout(stage)
        let rows = try #require(lookup(SearchRowsView.self, in: host))
        #expect((rows.enclosingScrollView?.contentView.bounds.minY ?? -1) == 0)
        let shown = everyRowHost(in: rows).filter { !$0.isHidden }
        #expect(!shown.isEmpty)
        for row in shown {
            let index = Int((row.frame.minY / rows.layout.stride).rounded())
            try #require(model.items.indices.contains(index))
            #expect(row.rootView.item.rowKey == model.items[index].rowKey)
            #expect(row.rootView.query == "forecast")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func clearingTheFieldKeepsTheSameListHiddenUntilTheNextResults() async throws {
        let stage = try await PagedStage(hosted: true)
        defer { stage.close() }
        let model = stage.model
        let host = try #require(stage.window.contentView)
        func finish() async throws {
            for _ in 0..<400 where model.loading {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(!model.loading)
            try await returnLayout(stage)
        }
        model.request.query = "forecast"
        try await finish()
        let rows = try #require(lookup(SearchRowsView.self, in: host))
        let width = rows.frame.width
        #expect(!rows.concealed && rows.loadsPictures)
        #expect(try returnHit(stage, row: 1) === rows)

        model.request.query = "forecasts"
        host.layoutSubtreeIfNeeded()
        #expect(!rows.concealed && !rows.loadsPictures)
        #expect(try returnHit(stage, row: 1) === rows)

        model.request.query = ""
        host.layoutSubtreeIfNeeded()
        #expect(rows.concealed)
        #expect(lookup(SearchRowsView.self, in: host) === rows)
        #expect(try returnHit(stage, row: 1) !== rows)

        try await finish()
        #expect(lookup(SearchRowsView.self, in: host) === rows)
        #expect(!rows.concealed && rows.loadsPictures)
        #expect(rows.frame.width == width)
        #expect(try returnHit(stage, row: 1) === rows)
    }

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["RECALL_PANEL_BACK_TIMING"] == "1"),
        .timeLimit(.minutes(10))
    )
    func backFromAMomentTimingOverFourHundredRows() async throws {
        let stage = try await PagedStage(hosted: true, screens: 400)
        defer { stage.close() }
        let model = stage.model
        let host = try #require(stage.window.contentView)
        try await stage.settle()
        for _ in 0..<20 where model.hasMore && model.items.count < 400 {
            stage.scroll(to: stage.limit)
            try await stage.settle()
            try await stage.load()
        }
        try #require(model.items.count == 400)
        let target = 200
        stage.scroll(to: CGFloat(target - 1) * stage.rows.layout.stride)
        try await returnLayout(stage)
        weak var list: SearchRowsView? = stage.rows
        var hosts = everyRowHost(in: host).map(Held.init)
        var listsRebuilt = 0
        var rowHostsCreated = 0
        var opens: [Double] = []
        var backs: [Double] = []
        var backFirst: [Double] = []
        for _ in 0..<12 {
            model.selection = target
            let opened = try await layoutCost(host, after: { stage.panel.handle(36) })
            #expect(model.detail != nil)
            opens.append(opened.1)
            let (first, total) = try await layoutCost(host, after: { stage.panel.handle(53) })
            try #require(model.detail == nil)
            try #require(model.items.count == 400)
            backFirst.append(first)
            backs.append(total)
            let current = try #require(lookup(SearchRowsView.self, in: host))
            if current !== list { listsRebuilt += 1 }
            list = current
            let shown = everyRowHost(in: host)
            rowHostsCreated += shown.filter { row in !hosts.contains { $0.view === row } }.count
            hosts = shown.map(Held.init)
        }
        let report: [String: Any] = [
            "rows": model.items.count,
            "reps": backs.count,
            "listsRebuilt": listsRebuilt,
            "rowHostsCreated": rowHostsCreated,
            "openP50": percentile(opens, 0.5),
            "openP95": percentile(opens, 0.95),
            "backFirstLayoutP50": percentile(backFirst, 0.5),
            "backFirstLayoutP95": percentile(backFirst, 0.95),
            "backTotalP50": percentile(backs, 0.5),
            "backTotalP95": percentile(backs, 0.95),
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print("RECALL_PANEL_BACK_TIMING \(String(decoding: data, as: UTF8.self))")
        #expect(model.items.count >= 400)
    }
}
