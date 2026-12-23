import AppKit
import Combine
import Foundation
import RecallCore
import RecallKit
import RecallProcessTestSupport
import SwiftUI
import Testing

@testable import RecallApp

@MainActor
final class PagedStage {
    static let size = NSSize(width: 720, height: 490)

    let fixture: PanelSearchFixture
    let search: PanelSearch
    let panel: SearchPanelController
    let model: SearchPanelModel
    let access: SelectionProbe
    let window: NSWindow
    let rows: SearchRowsView
    var now: TimeInterval = 1_000
    private(set) var demands = 0
    private var watching: AnyCancellable?
    private var target: NSView?

    init(hosted: Bool, screens: Int = 230, request: SearchRequest? = nil) async throws {
        _ = NSApplication.shared
        let fixture = try PanelSearchFixture()
        self.fixture = fixture
        let panel = SearchPanelController()
        self.panel = panel
        let access = SelectionProbe()
        self.access = access
        let words = [
            "forecast", "shipment", "checkout", "invoice", "warehouse", "training", "release",
            "interview", "inventory", "schedule", "design", "review", "quarter", "support",
            "contract", "roadmap", "metrics", "hiring", "travel", "budget", "vendor", "privacy",
        ]
        var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
        for index in 0..<screens {
            let lines = (0..<4).map { line in
                let picked = (0..<8).map { _ in
                    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    return words[Int(seed >> 33) % words.count]
                }
                return "Ticket \(index * 10 + line) \(picked.joined(separator: " "))"
            }
            try fixture.screen(Double(index) * 37, text: lines.joined(separator: "\n"))
        }
        let search = fixture.search
        self.search = search
        var state = MenuState()
        state.isDatabaseOpen = true
        let model = try #require(panel.prepare(search: search, state: state))
        self.model = model
        if let request { model.request = request }
        await model.refresh(model.request, using: search)
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        if hosted {
            let host = NSHostingView(
                rootView: SearchPanelView(
                    model: model,
                    marks: model.marks,
                    canAccess: { _ in access.allowed },
                    dismiss: {},
                    actions: panel.actions(model),
                    keepOpen: panel.keepOpen
                )
            )
            host.frame = NSRect(origin: .zero, size: Self.size)
            window.contentView = host
            var list: SearchRowsView?
            try await waitUntil("the list to appear") {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(25))
                list = Self.list(in: host)
                return list != nil
            }
            rows = try #require(list)
        } else {
            let scroll = SearchResultsScrollView(marks: model.marks)
            rows = scroll.rows
            scroll.rows.open = { index in
                model.selection = index
                model.open()
            }
            scroll.rows.focus = { model.selection = $0 }
            scroll.rows.reachedRow = { model.reachedRow($0) }
            scroll.frame = NSRect(origin: .zero, size: Self.size)
            let content = NSView(frame: scroll.frame)
            content.addSubview(scroll)
            window.contentView = content
            scroll.rows.update(
                query: "",
                cursor: model.selection,
                completed: model.completed,
                trailer: AnyView(Color.clear),
                trailerHeight: 44
            )
            content.layoutSubtreeIfNeeded()
        }
        rows.clock = { [unowned self] in self.now }
        watching = model.$pageDemand.sink { [weak self] demand in
            if demand != nil { self?.demands += 1 }
        }
    }

    private static func list(in view: NSView) -> SearchRowsView? {
        if let rows = view as? SearchRowsView { return rows }
        for child in view.subviews {
            if let rows = list(in: child) { return rows }
        }
        return nil
    }

    var marks: SearchSelectionModel { model.marks }
    var clip: NSClipView { rows.enclosingScrollView?.contentView ?? NSClipView() }
    var offset: CGFloat { clip.bounds.minY }
    var limit: CGFloat { rows.frame.height - clip.bounds.height }
    var lastVisibleRow: Int { Int((clip.bounds.maxY - 1) / rows.layout.stride) }

    func point(row: Int) -> NSPoint {
        let frame = rows.layout.frame(row, width: rows.bounds.width)
        return rows.convert(NSPoint(x: 240, y: frame.midY), to: nil)
    }

    func below(_ overshoot: CGFloat) -> NSPoint {
        NSPoint(x: 240, y: clip.convert(clip.bounds, to: nil).minY - overshoot)
    }

    func mouse(
        _ type: NSEvent.EventType,
        at point: NSPoint,
        flags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: flags,
                timestamp: now,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1
            )
        )
    }

    func send(
        _ type: NSEvent.EventType,
        at point: NSPoint,
        flags: NSEvent.ModifierFlags = []
    ) throws {
        let event = try mouse(type, at: point, flags: flags)
        switch type {
        case .leftMouseDown:
            let content = try #require(window.contentView)
            target = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
            #expect(target === rows)
            target?.mouseDown(with: event)
        case .leftMouseDragged:
            target?.mouseDragged(with: event)
        default:
            target?.mouseUp(with: event)
        }
    }

    func advance(_ seconds: TimeInterval) {
        for _ in 0..<Int((seconds / 0.05).rounded()) {
            now += 0.05
            rows.tick()
        }
    }

    func scroll(to y: CGFloat) {
        clip.setBoundsOrigin(NSPoint(x: 0, y: y))
        rows.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    func settle(file: StaticString = #fileID, line: UInt = #line) async throws {
        try await Task.sleep(for: .milliseconds(5))
        try await waitUntil("the list to settle", file: file, line: line) { !rows.isSettling }
    }

    func load(file: StaticString = #fileID, line: UInt = #line) async throws {
        let access = access
        try await waitUntil("the next page", file: file, line: line) {
            if model.pageDemand != nil || model.loadingMore {
                await model.loadMore(using: search) { access.allowed }
            }
            return model.pageDemand == nil && !model.loadingMore
        }
    }

    func close() {
        window.contentView = nil
        window.close()
        fixture.clean()
    }
}

extension SearchDragTests {
    @Test(.timeLimit(.minutes(10)), arguments: [true, false])
    func aDragHeldBelowTheListLoadsEveryPageAndKeepsItsAnchor(hosted: Bool) async throws {
        let stage = try await PagedStage(hosted: hosted)
        defer { stage.close() }
        let model = stage.model
        let first = model.items
        try #require(first.count == 40)
        try #require(model.hasMore)
        try await stage.settle()
        #expect(model.pageDemand == nil)
        let anchor = try #require(stage.marks.rows.ids[2])
        try stage.send(.leftMouseDown, at: stage.point(row: 2))
        try stage.send(.leftMouseDragged, at: stage.point(row: 4))
        try stage.send(.leftMouseDragged, at: stage.below(300))
        var counts = [first.count]
        for _ in 0..<20 where model.hasMore {
            stage.advance(2)
            #expect(model.pageDemand != nil)
            #expect(stage.rows.isAutoscrolling)
            try await stage.load()
            #expect(stage.marks.phase != .idle)
            #expect(stage.marks.selection.anchor == anchor)
            counts.append(model.items.count)
        }
        #expect(!model.hasMore)
        #expect(counts == counts.sorted())
        #expect(counts.count >= 5)
        let total = model.items.count
        #expect(total > 160)
        #expect(model.items.prefix(40).map(\.rowKey) == first.map(\.rowKey))
        #expect(Set(model.items.map(\.rowKey)).count == total)
        stage.advance(4)
        #expect(stage.offset == stage.limit)
        #expect(markedRows(stage.marks) == Array(2..<total))
        #expect(stage.marks.selection.anchor == anchor)
        #expect(stage.marks.lead == total - 1)
        #expect(stage.rows.isAutoscrolling)
        try stage.send(.leftMouseUp, at: stage.below(300))
        #expect(!stage.rows.isAutoscrolling)
        #expect(stage.marks.phase == .idle)
        #expect(markedRows(stage.marks) == Array(2..<total))
        #expect(model.selection == total - 1)
        #expect(model.detail == nil)
        #expect(model.pageDemand == nil)
    }

    @Test(.timeLimit(.minutes(10)), arguments: [true, false])
    func aRefusedPageLeavesTheHeldDragAndItsRowsAlone(hosted: Bool) async throws {
        let stage = try await PagedStage(hosted: hosted)
        defer { stage.close() }
        let model = stage.model
        let first = model.items
        try #require(first.count == 40)
        stage.access.allowed = false
        try stage.send(.leftMouseDown, at: stage.point(row: 2))
        try stage.send(.leftMouseDragged, at: stage.below(300))
        stage.advance(2)
        #expect(model.pageDemand != nil)
        try await stage.load()
        #expect(model.items == first)
        #expect(model.hasMore)
        #expect(markedRows(stage.marks) == Array(2...39))
        #expect(stage.rows.isAutoscrolling)
        stage.advance(0.5)
        #expect(model.pageDemand != nil)
        try await stage.load()
        #expect(model.items == first)
        stage.access.allowed = true
        stage.advance(0.5)
        #expect(model.pageDemand != nil)
        try await stage.load()
        #expect(model.items.count == 80)
        #expect(model.items.prefix(40).map(\.rowKey) == first.map(\.rowKey))
        stage.advance(2)
        #expect(markedRows(stage.marks) == Array(2...79))
        #expect(stage.panel.handle(125))
        #expect(stage.panel.handle(36))
        #expect(model.detail == nil)
        #expect(stage.panel.handle(53))
        #expect(stage.panel.model === model)
        #expect(!stage.rows.isAutoscrolling)
        #expect(stage.marks.phase == .idle)
        #expect(markedRows(stage.marks).isEmpty)
        #expect(model.items.count >= 80)
    }

    @Test(.timeLimit(.minutes(10)))
    func scrollingTheHostedListPastRowOneHundredAsksForPagesOnlyNearTheEnd() async throws {
        let stage = try await PagedStage(hosted: true)
        defer { stage.close() }
        let model = stage.model
        try #require(model.items.count == 40)
        try await stage.settle()
        #expect(model.pageDemand == nil)
        stage.scroll(to: 8 * stage.rows.layout.stride)
        try await stage.settle()
        #expect(model.pageDemand == nil)
        let asked = stage.demands
        stage.scroll(to: 24 * stage.rows.layout.stride)
        try await stage.settle()
        #expect(stage.lastVisibleRow >= 25)
        #expect(stage.demands > asked)
        try await stage.load()
        #expect(model.items.count == 80)
        #expect(stage.offset == 24 * stage.rows.layout.stride)
        var counts: [Int] = []
        for _ in 0..<20 where model.hasMore {
            let asked = stage.demands
            stage.scroll(to: stage.limit)
            try await stage.settle()
            #expect(stage.demands > asked)
            try await stage.load()
            counts.append(model.items.count)
        }
        #expect(!model.hasMore)
        #expect(counts.contains { $0 > 100 })
        stage.scroll(to: stage.limit)
        try await stage.settle()
        #expect(stage.lastVisibleRow >= 100)
        #expect(model.pageDemand == nil)
        try stage.send(.leftMouseDown, at: stage.point(row: model.items.count - 2))
        try stage.send(.leftMouseUp, at: stage.point(row: model.items.count - 2))
        #expect(model.detail?.rowKey == model.items[model.items.count - 2].rowKey)
    }

    @Test(.timeLimit(.minutes(10)))
    func shiftArrowCrossesIntoANewPageFromTheMovingEnd() async throws {
        let stage = try await PagedStage(hosted: false)
        defer { stage.close() }
        let model = stage.model
        let panel = stage.panel
        try #require(model.items.count == 40)
        model.selection = 30
        let anchor = try #require(stage.marks.rows.ids[30])
        for _ in 0..<9 { #expect(panel.handle(125, .shift)) }
        #expect(model.selection == 39)
        #expect(markedRows(stage.marks) == Array(30...39))
        #expect(model.pageDemand != nil)
        #expect(panel.handle(125, .shift))
        #expect(model.selection == 39)
        try await stage.load()
        #expect(model.items.count == 80)
        #expect(model.selection == 39)
        #expect(markedRows(stage.marks) == Array(30...39))
        #expect(panel.handle(125, .shift))
        #expect(panel.handle(125, .shift))
        #expect(model.selection == 41)
        #expect(markedRows(stage.marks) == Array(30...41))
        #expect(stage.marks.selection.anchor == anchor)
        #expect(panel.handle(126, .shift))
        #expect(markedRows(stage.marks) == Array(30...40))
        #expect(panel.handle(125))
        #expect(model.selection == 41)
        #expect(stage.marks.lead == nil)
        #expect(panel.handle(36, .command))
        #expect(markedRows(stage.marks) == Array(30...41))
        #expect(panel.handle(36))
        #expect(model.detail?.rowKey == model.items[41].rowKey)
        #expect(panel.handle(53))
        #expect(model.detail == nil)
        #expect(panel.handle(53))
        #expect(markedRows(stage.marks).isEmpty)
        #expect(panel.model === model)
        #expect(panel.handle(53))
        #expect(panel.model == nil)
    }
}
