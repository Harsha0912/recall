import Foundation
import RecallCore
import RecallKit
import Testing

private func moment(_ start: Double, updated: Double? = nil) -> Moment {
    Moment(
        timestamp: Date(timeIntervalSince1970: start),
        appName: "App",
        bundleID: "app",
        windowTitle: "Window",
        text: "text",
        source: .accessibility,
        updatedAt: updated.map { Date(timeIntervalSince1970: $0) }
    )
}

struct DwellCase: Sendable, CustomTestStringConvertible {
    var name: String
    var moments: [Moment]
    var expected: [TimeInterval]
    var testDescription: String { name }
}

let dwellCases = [
    DwellCase(
        name: "a gap under the cap counts in full",
        moments: [moment(0), moment(120)],
        expected: [120, 0]
    ),
    DwellCase(
        name: "a gap over the cap counts as the cap",
        moments: [moment(0), moment(8 * 3_600)],
        expected: [300, 0]
    ),
    DwellCase(
        name: "the last moment counts only its own updated span",
        moments: [moment(0, updated: 50)],
        expected: [50]
    ),
    DwellCase(
        name: "an updated span adds to the gap after it",
        moments: [moment(0, updated: 600), moment(660)],
        expected: [660, 0]
    ),
    DwellCase(
        name: "an update past the next start adds no gap",
        moments: [moment(0, updated: 100), moment(60)],
        expected: [100, 0]
    ),
    DwellCase(
        name: "unsorted input is answered in input order",
        moments: [moment(400), moment(0), moment(100)],
        expected: [0, 100, 300]
    ),
    DwellCase(name: "no moments", moments: [], expected: []),
]

@Test(arguments: dwellCases)
func dwellIsTheCappedGapPlusTheUpdatedSpan(_ dwellCase: DwellCase) {
    #expect(DwellEstimator.seconds(for: dwellCase.moments) == dwellCase.expected)
}

@Test func timeAwayFromTheMacDoesNotCount() {
    let away = DateInterval(
        start: Date(timeIntervalSince1970: 50),
        end: Date(timeIntervalSince1970: 250)
    )
    let moments = [moment(0), moment(100), moment(200), moment(300)]

    #expect(DwellEstimator.seconds(for: moments, away: [away]) == [50, 0, 50, 0])
}
