import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let day = Date(timeIntervalSince1970: 1_800_000_000)

private let pages: [(bundleID: String, url: String?)] = [
    ("com.example.notes", nil),
    ("com.example.vault", nil),
    ("", nil),
    ("com.example.web", "https://garden.example/a"),
    ("com.example.web", "https://bank.example/a"),
]

private let filter = ShareFilter(
    bundleIDs: ["com.example.vault"],
    hosts: ["bank.example"],
    intervals: [
        AppHideInterval(
            bundleID: "com.example.notes",
            start: day.addingTimeInterval(1_200),
            end: day.addingTimeInterval(2_400)
        )
    ]
)

private func byTime(
    _ store: MomentStore,
    _ id: UUID,
    from start: Date,
    to end: Date
) throws -> Moment? {
    try store.moments(from: start, to: end).first { $0.id == id }
}

@Test(arguments: [1, 2, 3] as [UInt64])
func aScreenReadByIDMatchesTheReadByTimeAsTheHistoryChanges(seed: UInt64) throws {
    var random = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let database = try TempDatabase().openDatabase()
    let moments = database.moments
    let stores = [
        moments, database.hiding(ShareFilter()).moments, database.hiding(filter).moments,
    ]
    var saved: [(id: UUID, start: Date)] = []
    var found = [0, 0, 0]
    var missing = [0, 0, 0]

    func add() throws {
        let page = pages[Int.random(in: 0..<pages.count, using: &random)]
        let fresh = day.addingTimeInterval(Double.random(in: 0..<3_600, using: &random))
        let shared = saved.randomElement(using: &random)?.start
        let start = Int.random(in: 0..<4, using: &random) == 0 ? shared ?? fresh : fresh
        let length = Double.random(in: 0..<90, using: &random)
        let moment = Moment(
            timestamp: start,
            appName: "Fixture",
            bundleID: page.bundleID,
            windowTitle: "Page",
            url: page.url,
            text: "line \(saved.count)",
            source: .accessibility,
            updatedAt: Bool.random(using: &random) ? start.addingTimeInterval(length) : nil
        )
        try moments.insert(moment)
        saved.append((moment.id, start))
    }

    for _ in 0..<40 { try add() }
    for step in 0..<200 {
        let target = try #require(saved.randomElement(using: &random))
        let row = try moments.storedRow(id: target.id)?.moment
        let action = Int.random(in: 0..<7, using: &random)
        if action == 0 {
            try add()
        } else if action == 1 {
            try moments.delete(from: target.start, to: target.start.addingTimeInterval(0.001))
        } else if action == 2, let row {
            try moments.empty(target.id, endingAt: row.updatedAt)
        } else if var row {
            let last = row.updatedAt ?? row.timestamp
            switch action {
            case 3:
                row.updatedAt = last.addingTimeInterval(Double.random(in: 1..<600, using: &random))
            case 4:
                row.updatedAt = row.timestamp.addingTimeInterval(
                    Double.random(in: -5..<5, using: &random)
                )
            case 5:
                row.text += "\njoined \(step)"
                row.updatedAt = last.addingTimeInterval(30)
            default:
                row.url = pages[Int.random(in: 0..<pages.count, using: &random)].url
            }
            try moments.update(row)
        }

        let checked = [target] + (0..<3).compactMap { _ in saved.randomElement(using: &random) }
        for (id, start) in checked {
            let other = day.addingTimeInterval(Double.random(in: 0..<3_600, using: &random))
            let ranges = [
                (start, start.addingTimeInterval(0.001)),
                (other, other.addingTimeInterval(Double.random(in: 0..<900, using: &random))),
            ]
            for (index, store) in stores.enumerated() {
                for (from, to) in ranges {
                    let expected = try byTime(store, id, from: from, to: to)
                    #expect(try store.moment(id: id, from: from, to: to) == expected)
                    if expected == nil { missing[index] += 1 } else { found[index] += 1 }
                }
            }
        }
    }
    #expect(found.allSatisfy { $0 > 20 })
    #expect(missing.allSatisfy { $0 > 20 })
}

@Test func screensWithTheSameStartAreToldApartByID() throws {
    let database = try TempDatabase().openDatabase()
    let first = makeMoment("ledger")
    let second = makeMoment("garden")
    try database.moments.insert(first)
    try database.moments.insert(second)
    let end = first.timestamp.addingTimeInterval(0.001)

    #expect(
        try database.moments.moment(id: first.id, from: first.timestamp, to: end) == first
    )
    #expect(
        try database.moments.moment(id: second.id, from: first.timestamp, to: end) == second
    )
    #expect(try database.moments.moment(id: UUID(), from: first.timestamp, to: end) == nil)
}

@Test func aScreenThatEndsBeforeItStartsIsNotRead() throws {
    let database = try TempDatabase().openDatabase()
    var moment = makeMoment("ledger")
    moment.updatedAt = moment.timestamp.addingTimeInterval(-5)
    try database.moments.insert(moment)
    let end = moment.timestamp.addingTimeInterval(0.001)

    for store in [database.moments, database.hiding(filter).moments] {
        #expect(try byTime(store, moment.id, from: moment.timestamp, to: end) == nil)
        #expect(try store.moment(id: moment.id, from: moment.timestamp, to: end) == nil)
    }
}
