import Foundation
import RecallCore
import RecallKit
import Testing

private let day: TimeInterval = 86_400

private func moment(_ start: Double, project: String, updated: Double? = nil) -> Moment {
    Moment(
        timestamp: Date(timeIntervalSince1970: start),
        appName: "Code",
        bundleID: "code",
        windowTitle: project,
        text: "",
        source: .accessibility,
        updatedAt: updated.map { Date(timeIntervalSince1970: $0) }
    )
}

private func project(_ moment: Moment) -> String? {
    moment.windowTitle == "none" ? nil : moment.windowTitle
}

private func syntheticWeek() -> [Moment] {
    var moments: [Moment] = []
    for index in 0..<7 {
        let start = Double(index) * day + 9 * 3_600
        moments += [
            moment(start, project: "recall"),
            moment(start + 600, project: "billing", updated: start + 900),
            moment(start + 1_200, project: "none"),
            moment(start + 1_500, project: "recall"),
        ]
    }
    return moments
}

@Test func theWeekTotalIsTheDwellTotal() {
    let moments = syntheticWeek()
    let away = [
        DateInterval(
            start: Date(timeIntervalSince1970: 2 * day + 9 * 3_600 + 100),
            duration: 200
        ),
    ]
    let rollup = WeekRollup.make(moments: moments, away: away, key: project)
    let dwell = DwellEstimator.seconds(for: moments, away: away).reduce(0, +)

    #expect(rollup.total == dwell)
}

@Test func timeIsSplitByProjectKey() {
    let rollup = WeekRollup.make(moments: syntheticWeek(), key: project)

    #expect(rollup.seconds == ["recall": 7 * 600 + 6 * 300, "billing": 7 * 600])
    #expect(rollup.unassigned == 7 * 300)
    #expect(rollup.ranked.map { $0.key } == ["recall", "billing"])
}

@Test func overnightGapsAndAwayTimeDoNotCount() {
    let moments = [
        moment(0, project: "recall"),
        moment(100, project: "billing"),
        moment(day, project: "recall"),
    ]
    let away = [
        DateInterval(
            start: Date(timeIntervalSince1970: 150),
            end: Date(timeIntervalSince1970: 400)
        ),
    ]
    let rollup = WeekRollup.make(moments: moments, away: away, key: project)

    #expect(rollup.seconds == ["recall": 100, "billing": 50])
    #expect(rollup.unassigned == 0)
}

@Test func anEmptyKeyCountsAsUnassigned() {
    let moments = [moment(0, project: "recall"), moment(60, project: "", updated: 90)]
    let rollup = WeekRollup.make(moments: moments, key: project)

    #expect(rollup.seconds == ["recall": 60])
    #expect(rollup.unassigned == 30)
    #expect(rollup.total == 90)
}

@Test func noMomentsIsAnEmptyRollup() {
    let rollup = WeekRollup.make(moments: [], key: project)

    #expect(rollup == WeekRollup())
    #expect(rollup.total == 0)
    #expect(rollup.ranked.isEmpty)
}
