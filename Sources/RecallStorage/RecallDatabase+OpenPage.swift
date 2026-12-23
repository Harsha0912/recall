import Foundation
import RecallCore

struct OpenPages {
    var groups: [(pages: [SavedPage], kept: SavedPage?)] = []
    var mayHaveKept = false

    var count: Int { groups.reduce(0) { $0 + $1.pages.count } }
    var earliest: Date? { groups.flatMap(\.pages).map(\.timestamp).min() }
}

extension RecallDatabase {
    func findOpenPages(from start: Date, to end: Date) throws -> OpenPages {
        guard start > .distantPast else { return OpenPages() }
        return try database.locked {
            let changed = try moments.pages(savedBefore: start, changedSince: start, before: end)
            let answer: (page: OpenPage?, mayHaveKept: Bool) =
                if let page = changed.first { (OpenPage(page), false) } else {
                    try openPage(at: start, end)
                }
            var found = OpenPages(mayHaveKept: answer.mayHaveKept)
            if let open = answer.page {
                found.groups = try moments.addingEarlierRecords(to: open, before: end)
            }
            let taken = Set(found.groups.flatMap(\.pages).map(\.rowID))
            for page in changed where !taken.contains(page.rowID) {
                found.groups.append(([page], nil))
            }
            return found
        }
    }

    func remove(_ open: OpenPages, before start: Date, keepingEntry: Bool) throws -> Int {
        var deletedPins = 0
        for (pages, kept) in open.groups {
            for page in pages { try remove(page, before: start, keepingEntry: keepingEntry) }
            for (page, earlier) in zip(pages, pages.dropFirst().map(Optional.some) + [kept]) {
                deletedPins += try pins.delete(on: page, after: earlier, before: start)
            }
        }
        return deletedPins
    }

    private func openPage(at start: Date, _ end: Date) throws
        -> (page: OpenPage?, mayHaveKept: Bool)
    {
        guard let newest = try moments.newestPage(savedBefore: start), !newest.isEmptied else {
            return (nil, false)
        }
        let front = moments.frontPages
        let answer = front.page(at: start)
        switch answer {
        case .unknown:
            return (nil, true)
        case .page(let id):
            let page = try moments.page(id: id, savedBefore: start)
            return (page.flatMap { $0.isEmptied ? nil : OpenPage($0) }, false)
        case .notLooking where !front.deletesPageSeenAgainAfterABreak:
            return (nil, false)
        case .anotherWindow, .notLooking, .noAnswer:
            guard let id = front.lastPage(before: start) else {
                let again = try moments.openPage(newest, seenAgainBefore: end)
                return (nil, again != nil || answer == .noAnswer)
            }
            guard let last = try moments.page(id: id, savedBefore: start), !last.isEmptied else {
                return (nil, false)
            }
            if front.saw(id, since: start, before: end)
                || front.sawPart(after: id, since: start, before: end)
            {
                return (OpenPage(last), false)
            }
            let again = try moments.openPage(last, seenAgainBefore: end)
            return (again, again == nil && answer == .noAnswer)
        }
    }

    private func remove(_ page: SavedPage, before start: Date, keepingEntry: Bool) throws {
        let keeps = try keepingEntry || video.hasPictures(from: page.timestamp, before: start)
        try moments.remove(page, before: start, keepingEntry: keeps)
    }
}

extension MomentStore {
    func addingEarlierRecords(to open: OpenPage, before end: Date) throws
        -> [(pages: [SavedPage], kept: SavedPage?)]
    {
        var open = open
        guard let newest = open.pages.last else { return [] }
        var groups: [(pages: [SavedPage], kept: SavedPage?)] = []
        var pages = open.pages
        var next = try self.page(savedBefore: newest.rowID)
        for part in UUID(uuidString: newest.id).map(frontPages.parts(before:)) ?? [] {
            guard let earlier = next, earlier.id == part.id.uuidString, !earlier.isEmptied else {
                break
            }
            if part.isShown {
                open.add(part: earlier)
                pages.append(earlier)
            } else if !pages.isEmpty {
                groups.append((pages, earlier))
                pages = []
            }
            next = try self.page(savedBefore: earlier.rowID)
        }
        while let earlier = next.map({ withLastSight($0, before: end) }),
            open.add(copyIfHeld: earlier)
        {
            pages.append(earlier)
            next = try self.page(savedBefore: earlier.rowID)
        }
        if !pages.isEmpty { groups.append((pages, next)) }
        return groups
    }

    func withLastSight(_ page: SavedPage, before end: Date) -> SavedPage {
        guard let id = UUID(uuidString: page.id),
            let seen = frontPages.lastSight(of: id, before: end)
        else { return page }
        var page = page
        page.end = max(page.end, seen)
        return page
    }

    func openPage(_ last: SavedPage, seenAgainBefore end: Date) throws -> OpenPage? {
        let statement = try database.prepare(
            """
            SELECT rowid, window_title, url FROM moments
            WHERE rowid > ?1 AND bundle_id = ?2 AND timestamp < ?3 ORDER BY rowid
            """
        )
        try statement.bind(last.rowID, at: 1)
        try statement.bind(last.bundleID, at: 2)
        try statement.bind(end, at: 3)
        let seen = withLastSight(last, before: end)
        while try statement.step() {
            let title = statement.string(at: 1) ?? ""
            guard last.isSamePage(title: title, url: statement.string(at: 2)) else { continue }
            let later = try pages("m.rowid = ?1", limit: 1) {
                try $0.bind(statement.int64(at: 0), at: 1)
            }
            if let later = later.first, let open = OpenPage(seen, seenAgainAs: later) {
                return open
            }
        }
        return nil
    }

    func pages(savedBefore start: Date, changedSince change: Date, before end: Date) throws
        -> [SavedPage]
    {
        try pages("m.timestamp < ?1 AND m.updated_at >= ?2 AND m.timestamp < ?3", limit: -1) {
            try $0.bind(start, at: 1)
            try $0.bind(change, at: 2)
            try $0.bind(end, at: 3)
        }
    }

    func newestPage(savedBefore start: Date) throws -> SavedPage? {
        try firstPage("(+m.timestamp < ?1 OR m.updated_at < ?1)") {
            try $0.bind(start, at: 1)
        }
    }

    func page(id: UUID, savedBefore start: Date) throws -> SavedPage? {
        try firstPage("(+m.timestamp < ?1 OR m.updated_at < ?1) AND m.id = ?2") {
            try $0.bind(start, at: 1)
            try $0.bind(id.uuidString, at: 2)
        }
    }

    private func page(savedBefore rowID: Int64) throws -> SavedPage? {
        try firstPage("m.rowid < ?1") {
            try $0.bind(rowID, at: 1)
        }
    }

    private func firstPage(
        _ condition: String,
        binding bind: (Statement) throws -> Void
    ) throws -> SavedPage? {
        try pages(condition, limit: 1, binding: bind).first
    }

    private func pages(
        _ condition: String,
        order: String = "m.rowid DESC",
        limit: Int,
        binding bind: (Statement) throws -> Void
    ) throws -> [SavedPage] {
        let statement = try database.prepare(
            """
            SELECT m.rowid, m.id, m.timestamp, max(m.timestamp, coalesce(m.updated_at, m.timestamp)),
                   m.app_name, m.bundle_id, m.window_title, m.url, \(Self.text)
            FROM moments AS m
            WHERE \(condition) AND \(Self.originalSQL("m.")) ORDER BY \(order) LIMIT \(limit)
            """
        )
        try bind(statement)
        var pages: [SavedPage] = []
        while try statement.step() {
            pages.append(
                SavedPage(
                    rowID: statement.int64(at: 0),
                    id: statement.string(at: 1) ?? "",
                    timestamp: statement.date(at: 2),
                    end: statement.date(at: 3),
                    appName: statement.string(at: 4) ?? "",
                    bundleID: statement.string(at: 5) ?? "",
                    title: statement.string(at: 6) ?? "",
                    url: statement.string(at: 7),
                    text: statement.string(at: 8) ?? ""
                )
            )
        }
        return pages
    }

    func delete(_ page: SavedPage) throws {
        let statement = try database.prepare("DELETE FROM moments WHERE rowid = ?1")
        try statement.bind(page.rowID, at: 1)
        _ = try statement.step()
    }
}

extension PinStore {
    static let longestPinLead: TimeInterval = 10

    func delete(on page: SavedPage, after earlier: SavedPage?, before end: Date) throws -> Int {
        var first = page.timestamp
        if earlier?.isSamePage(as: page) != true {
            let lead = first.addingTimeInterval(-Self.longestPinLead)
            first = min(first, max(lead, earlier?.timestamp ?? lead))
        }
        let statement = try database.prepare(
            """
            DELETE FROM pins WHERE time >= ?1 AND time < ?2
              AND app = ?3 AND title = ?4 AND url IS ?5
              AND NOT EXISTS (
                SELECT 1 FROM moments
                WHERE timestamp > ?6 AND timestamp <= pins.time
                  AND app_name = ?3 AND window_title = ?4 AND url IS ?5
              )
            """
        )
        try TimeRange.bind(first, end, to: statement)
        try statement.bind(page.appName, at: 3)
        try statement.bind(page.title, at: 4)
        try statement.bind(page.url, at: 5)
        try statement.bind(page.timestamp, at: 6)
        _ = try statement.step()
        return database.changes
    }
}
