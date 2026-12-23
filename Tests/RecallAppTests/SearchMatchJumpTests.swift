import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallProcessTestSupport
import RecallStorage
import SwiftUI
import Testing

@testable import RecallApp

@MainActor
private func scrollViews(in view: NSView) -> [NSScrollView] {
    var found: [NSScrollView] = []
    if let scroll = view as? NSScrollView { found.append(scroll) }
    for child in view.subviews { found += scrollViews(in: child) }
    return found
}

@MainActor @Test(.timeLimit(.minutes(10)))
func returnInAnOpenedResultGoesToTheWordsThatWereSearchedFor() async throws {
    _ = NSApplication.shared
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let filler = (0..<120).map { "Paragraph \($0) covers trains, hotels and meals." }
    let text =
        (filler + ["The reimbursement deadline is the 25th."] + filler
        + ["Ask about a late reimbursement deadline."] + filler)
        .joined(separator: "\n")
    try fixture.screen(0, text: text)
    let panel = SearchPanelController()
    var state = MenuState()
    state.isDatabaseOpen = true
    let model = try #require(panel.prepare(search: fixture.search, state: state))
    model.request.query = "reimbursement deadline"
    await model.refresh(model.request, using: fixture.search)
    try #require(model.items.count == 1)
    let host = NSHostingView(
        rootView: SearchPanelView(
            model: model,
            marks: model.marks,
            canAccess: { _ in true },
            dismiss: {},
            actions: panel.actions(model),
            keepOpen: panel.keepOpen
        )
    )
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 720, height: 490),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
        window.contentView = nil
        window.close()
    }
    try #require(panel.handle(36))
    var opened: NSScrollView?
    try await waitUntil("the opened text") {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(20))
        opened = scrollViews(in: host).first {
            !($0 is SearchResultsScrollView) && ($0.documentView?.frame.height ?? 0) > 3_000
        }
        return opened != nil
    }
    let scroll = try #require(opened)
    let height = try #require(scroll.documentView?.frame.height)
    #expect(scroll.contentView.bounds.minY == 0)
    #expect(panel.handle(36))
    try await waitUntil("the first match") {
        host.layoutSubtreeIfNeeded()
        return scroll.contentView.bounds.minY != 0
    }
    let first = scroll.contentView.bounds.midY / height
    #expect((0.33...0.4).contains(first))
    #expect(panel.handle(36))
    try await waitUntil("the second match") {
        host.layoutSubtreeIfNeeded()
        return scroll.contentView.bounds.midY / height >= 0.5
    }
    #expect((0.64...0.71).contains(scroll.contentView.bounds.midY / height))
    #expect(panel.handle(36))
    try await waitUntil("the first match again") {
        host.layoutSubtreeIfNeeded()
        return scroll.contentView.bounds.midY / height <= 0.5
    }
    #expect(abs(scroll.contentView.bounds.midY / height - first) < 0.01)
    #expect(scroll.documentView?.frame.height == height)
    #expect(model.detail != nil)
    #expect(panel.handle(53))
    #expect(model.detail == nil)
}
