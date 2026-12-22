import SwiftUI

struct BringIntoView: NSViewRepresentable {
    let mark: SettingsMark

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        guard view.mark != mark else { return }
        view.mark = mark
        view.bring()
    }

    final class Anchor: NSView {
        var mark: SettingsMark?
        private var pending: Task<Void, Never>?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { pending?.cancel() } else { bring() }
        }

        func bring() {
            pending?.cancel()
            guard let mark, !mark.isInView else { return }
            pending = Task { [weak self] in
                for _ in 0..<3 {
                    try? await Task.sleep(for: .milliseconds(40))
                    guard !Task.isCancelled, let self else { return }
                    self.center()
                }
                mark.isInView = true
            }
        }

        private func center() {
            guard let scroll = enclosingScrollView, let page = scroll.documentView else { return }
            let clip = scroll.contentView
            let place = convert(bounds, to: page)
            let last = max(page.frame.height - clip.bounds.height, 0)
            let y = min(max(place.midY - clip.bounds.height / 2, 0), last)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            scroll.reflectScrolledClipView(clip)
        }
    }
}
