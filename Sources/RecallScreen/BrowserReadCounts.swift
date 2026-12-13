import Foundation

package final class BrowserReadCounts: @unchecked Sendable {
    package enum Event: String, CaseIterable, Sendable {
        case walk, cached, noPlace, pageUncertain, interfaceOnly, empty, document, staticText,
            eligible
        case limit, protectedOrFailedRole, missingRole, missingValue, field, addressConflict
        case areaReadFailed, areaMissingAddress, areaConflict, multipleAreas, childrenFailed
        case frontMismatch, noFrame, windowMismatch, stale, cropFailed, scheduled
        case allUnstamped, allFiltered, allOutside, documentRequested
    }

    private let lock = NSLock()
    private var totals: [Event: Int] = [:]

    package init() {}

    package func record(_ event: Event) {
        lock.withLock { totals[event, default: 0] += 1 }
    }

    package var summary: String {
        lock.withLock {
            let fields = Event.allCases.compactMap { event in
                totals[event].map { "\(event.rawValue)=\($0)" }
            }
            return (["Verification browser"] + fields).joined(separator: " ")
        }
    }
}
