import Foundation

public final class BrowserAddressMemory: @unchecked Sendable {
    struct Remembered: Equatable, Sendable {
        var read: WindowRead
        var title: String
        var accessibilityTitles: [String]
    }

    private let lock = NSLock()
    private var remembered: [UInt32: Remembered] = [:]

    public init() {}

    var count: Int { lock.withLock { remembered.count } }

    func recall(_ fresh: BrowserWindowReads, windows: [ScreenWindow]) -> BrowserWindowReads {
        lock.withLock {
            let listed = Set(windows.map(\.windowID))
            remembered = remembered.filter { listed.contains($0.key) }
            var reads = fresh
            for window in windows {
                if let read = Self.read(of: window.windowID, in: fresh) {
                    let titles = fresh.accessibilityTitles[window.windowID] ?? []
                    let titled = !titles.isEmpty && !titles.contains(where: \.isEmpty)
                    remembered[window.windowID] =
                        titled
                        ? Remembered(read: read, title: window.title, accessibilityTitles: titles)
                        : nil
                    continue
                }
                guard !window.isOnScreen else {
                    remembered[window.windowID] = nil
                    continue
                }
                guard let kept = remembered[window.windowID] else { continue }
                guard !window.title.isEmpty, kept.title == window.title else {
                    remembered[window.windowID] = nil
                    continue
                }
                reads.unreadable.remove(window.windowID)
                reads.accessibilityTitles[window.windowID] = kept.accessibilityTitles
                switch kept.read {
                case .address(let address): reads.addresses[window.windowID] = address
                case .internalPage: reads.internalPages.insert(window.windowID)
                case .sourceView(let address): reads.sourceViews[window.windowID] = address
                case .unreadable: break
                }
            }
            return reads
        }
    }

    private static func read(of windowID: UInt32, in reads: BrowserWindowReads) -> WindowRead? {
        if let address = reads.addresses[windowID] { return .address(address) }
        if reads.internalPages.contains(windowID) { return .internalPage }
        if let address = reads.sourceViews[windowID] { return .sourceView(address) }
        return nil
    }
}
