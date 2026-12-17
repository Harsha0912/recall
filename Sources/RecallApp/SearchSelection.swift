import Foundation
import RecallKit

enum SearchEntryID: Hashable, Sendable {
    case screen(UUID)
    case audio(Int64)

    init?(_ source: SearchItem.Source) {
        switch source {
        case .screen(let moment):
            self = .screen(moment.id)
        case .audio(let record):
            guard let id = record.id else { return nil }
            self = .audio(id)
        }
    }
}

extension SearchItem.Source {
    var span: Range<Date> {
        switch self {
        case .screen(let moment):
            moment.timestamp..<max(moment.timestamp, moment.updatedAt ?? moment.timestamp)
        case .audio(let record):
            record.startedAt..<max(record.startedAt, record.endedAt)
        }
    }
}

struct SearchRows: Sendable {
    let items: [SearchItem]
    let ids: [SearchEntryID?]
    private let positions: [SearchEntryID: Int]

    init(_ items: [SearchItem] = []) {
        self.items = items
        ids = items.map { SearchEntryID($0.source) }
        var positions: [SearchEntryID: Int] = [:]
        for (index, id) in ids.enumerated() {
            if let id, positions[id] == nil { positions[id] = index }
        }
        self.positions = positions
    }

    var count: Int { items.count }

    func index(of id: SearchEntryID) -> Int? { positions[id] }
}

struct SearchSelection: Equatable, Sendable {
    enum Start: Sendable {
        case replace
        case toggle
        case extend
    }

    struct Rejected: Equatable, Sendable {
        var changed = 0
        var missing = 0
    }

    struct Summary: Equatable, Sendable {
        var count = 0
        var runs = 0
        var skipped = 0

        var gaps: Int { max(0, runs - 1) }
    }

    typealias Marks = [SearchEntryID: SearchItem.Source]

    private(set) var marks: Marks = [:]
    private(set) var anchor: SearchEntryID?
    private(set) var lead: SearchEntryID?
    private var base: Marks = [:]
    private var removing = false

    var isEmpty: Bool { marks.isEmpty }
    var count: Int { marks.count }

    func contains(_ id: SearchEntryID?) -> Bool {
        id.map { marks[$0] != nil } ?? false
    }

    @discardableResult
    mutating func begin(
        _ start: Start,
        at index: Int,
        fallback: Int? = nil,
        in rows: SearchRows
    ) -> Bool {
        guard rows.ids.indices.contains(index) else { return false }
        switch start {
        case .replace:
            guard let id = rows.ids[index] else {
                clear()
                return false
            }
            base = [:]
            removing = false
            anchor = id
        case .toggle:
            guard let id = rows.ids[index] else { return false }
            base = marks
            removing = marks[id] != nil
            anchor = id
        case .extend:
            if removing {
                base = marks
                removing = false
            }
            if anchor.flatMap(rows.index(of:)) == nil {
                let origin = fallback.flatMap { rows.ids.indices.contains($0) ? $0 : nil } ?? index
                guard let id = rows.ids[origin] else { return false }
                base = marks
                anchor = id
            }
        }
        extend(to: index, in: rows)
        return true
    }

    mutating func extend(to index: Int, in rows: SearchRows) {
        guard let anchor, let origin = rows.index(of: anchor), rows.ids.indices.contains(index)
        else { return }
        var next = base
        for position in min(origin, index)...max(origin, index) {
            guard let id = rows.ids[position] else { continue }
            next[id] = removing ? nil : rows.items[position].source
        }
        marks = next
        let towardAnchor = stride(from: index, through: origin, by: index < origin ? 1 : -1)
        lead = towardAnchor.lazy.compactMap { rows.ids[$0] }.first
    }

    mutating func forgetLead() {
        lead = nil
    }

    mutating func release() {
        anchor = nil
        lead = nil
        base = marks
        removing = false
    }

    mutating func clear() {
        self = SearchSelection()
    }

    mutating func reconcile(with rows: SearchRows) -> Rejected {
        var rejected = Rejected()
        func kept(_ held: Marks, counting: Bool) -> Marks {
            held.filter { id, source in
                guard let index = rows.index(of: id) else {
                    if counting { rejected.missing += 1 }
                    return false
                }
                guard rows.items[index].source == source else {
                    if counting { rejected.changed += 1 }
                    return false
                }
                return true
            }
        }
        marks = kept(marks, counting: true)
        base = kept(base, counting: false)
        if anchor.flatMap(rows.index(of:)) == nil { anchor = nil }
        if lead.flatMap(rows.index(of:)) == nil { lead = nil }
        return rejected
    }

    func items(in rows: SearchRows) -> [SearchItem] {
        rows.items.indices.compactMap { index in
            guard let id = rows.ids[index], rows.index(of: id) == index,
                marks[id] == rows.items[index].source
            else { return nil }
            return rows.items[index]
        }
    }

    func summary(in rows: SearchRows) -> Summary {
        var summary = Summary()
        var open = false
        var pending = 0
        for id in rows.ids {
            if contains(id) {
                summary.count += 1
                if !open {
                    summary.runs += 1
                    summary.skipped += summary.runs > 1 ? pending : 0
                }
                open = true
                pending = 0
            } else {
                open = false
                pending += 1
            }
        }
        return summary
    }
}
