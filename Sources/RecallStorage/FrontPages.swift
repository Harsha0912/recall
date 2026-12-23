import Foundation

package final class FrontPages: @unchecked Sendable {
    enum Answer: Equatable {
        case page(UUID)
        case anotherWindow
        case notLooking
        case noAnswer
        case unknown
    }

    private enum Sight: Equatable {
        case page(UUID)
        case anotherWindow
        case notLooking
        case noAnswer

        var isRead: Bool { self != .notLooking && self != .noAnswer }
    }

    private struct Stretch {
        let sight: Sight
        let first: Date
        var last: Date
        var until: Date?

        var page: UUID? {
            guard case .page(let id) = sight else { return nil }
            return id
        }
    }

    private struct Part {
        let earlier: UUID?
        let order: Int
        var shownThrough: Int

        func isShown(with later: Part) -> Bool {
            order < later.order && later.order <= shownThrough
        }
    }

    static let shortestAllowance: TimeInterval = 30
    static let longestMemory: TimeInterval = 8 * 24 * 60 * 60
    static let mostStretches = 200_000

    var deletesPageSeenAgainAfterABreak = true

    private let lock = NSLock()
    private var allowance = shortestAllowance
    private var stretches: [Stretch] = []
    private var parts: [UUID: Part] = [:]
    private var newestPart = 0

    package init() {}

    package func expectReads(every interval: TimeInterval) {
        lock.withLock { allowance = max(Self.shortestAllowance, 3 * interval) }
    }

    package func saw(_ page: UUID?, at time: Date) {
        note(page.map(Sight.page) ?? .anotherWindow, at: time)
    }

    package func stoppedLooking(at time: Date) {
        note(.notLooking, at: time)
    }

    package func couldNotSee(at time: Date) {
        note(.noAnswer, at: time)
    }

    package func note(part: UUID, after earlier: UUID, stillShown: [UUID]) {
        lock.withLock {
            if parts[earlier] == nil {
                newestPart += 1
                parts[earlier] = Part(earlier: nil, order: newestPart, shownThrough: newestPart)
            }
            newestPart += 1
            for id in stillShown + [earlier] { parts[id]?.shownThrough = newestPart }
            parts[part] = Part(earlier: earlier, order: newestPart, shownThrough: newestPart)
        }
    }

    func parts(before page: UUID) -> [(id: UUID, isShown: Bool)] {
        lock.withLock {
            guard let newest = parts[page] else { return [] }
            var found: [(id: UUID, isShown: Bool)] = []
            var needed = 0
            var current = newest
            while let id = current.earlier, let earlier = parts[id] {
                found.append((id, earlier.isShown(with: newest)))
                if earlier.isShown(with: newest) { needed = found.count }
                current = earlier
            }
            return Array(found.prefix(needed))
        }
    }

    func sawPart(after page: UUID, since start: Date, before end: Date) -> Bool {
        lock.withLock {
            guard let part = parts[page] else { return false }
            return stretches.contains { stretch in
                guard stretch.last >= start, stretch.first < end,
                    let later = stretch.page.flatMap({ parts[$0] })
                else { return false }
                return part.isShown(with: later)
            }
        }
    }

    func page(at time: Date) -> Answer {
        lock.withLock {
            guard let start = stretches.map(\.first).min(), start <= time else { return .unknown }
            let shown = stretches.last { stretch in
                guard stretch.sight.isRead else {
                    return stretch.first < time && time <= stretch.until ?? .distantFuture
                }
                return stretch.first <= time && time <= stretch.until ?? end(of: stretch)
            }
            guard let shown else { return .noAnswer }
            switch shown.sight {
            case .page(let id): return .page(id)
            case .anotherWindow: return .anotherWindow
            case .notLooking: return .notLooking
            case .noAnswer: return .noAnswer
            }
        }
    }

    func saw(_ page: UUID, since start: Date, before end: Date) -> Bool {
        lock.withLock {
            stretches.contains { $0.page == page && $0.last >= start && $0.first < end }
        }
    }

    func lastPage(before time: Date) -> UUID? {
        lock.withLock { stretches.last { $0.first <= time && $0.page != nil }?.page }
    }

    func lastSight(of page: UUID, before end: Date) -> Date? {
        lock.withLock {
            stretches.last { $0.page == page && $0.first < end }.map { min($0.last, end) }
        }
    }

    private func note(_ sight: Sight, at time: Date) {
        lock.withLock {
            if let index = stretches.indices.last {
                let current = stretches[index]
                let gap = time.timeIntervalSince(current.last)
                if current.sight == sight, !sight.isRead || (gap >= 0 && gap <= allowance) {
                    stretches[index].last = max(current.last, time)
                    return
                }
                let latest = current.sight.isRead ? min(time, end(of: current)) : time
                stretches[index].until = max(current.last, latest)
            }
            stretches.append(Stretch(sight: sight, first: time, last: time))
            forgetOld(at: time)
        }
    }

    private func end(of stretch: Stretch) -> Date {
        stretch.last.addingTimeInterval(allowance)
    }

    private func forgetOld(at time: Date) {
        guard stretches.count % 1_000 == 0 else { return }
        let cutoff = time.addingTimeInterval(-Self.longestMemory)
        let old = stretches.prefix { $0.last < cutoff }.count
        let extra = max(old, stretches.count - Self.mostStretches)
        guard extra > 0 else { return }
        stretches.removeFirst(min(extra, stretches.count - 1))
        let known = Set(stretches.compactMap(\.page))
        parts = parts.filter { known.contains($0.key) }
    }
}
