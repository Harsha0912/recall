import Foundation
import Testing

private enum GeneratedAgentSummaries {
    static let rows: [AgentSummaryCase] = [
        .init(
            day: "2026-12-02",
            text: """
                Me withdrew the offer to collect the samples on Friday. Nia committed
                to collecting them on Monday instead. Me agreed that Monday replaces
                Friday.
                """.replacingOccurrences(of: "\n", with: " "),
            refs: ["audio@09:05", "audio@09:07", "audio@09:08", "audio@09:09"]
        ),
        .init(
            day: "2026-12-03",
            text: """
                Ren suggested moving the workshop to the harbor. Me suggested the
                library as another option. Ren confirmed that no venue had been chosen
                and nobody had been assigned.
                """.replacingOccurrences(of: "\n", with: " "),
            refs: ["audio@11:01", "audio@11:02", "audio@11:03"]
        ),
        .init(
            day: "2026-12-04",
            text: """
                Ira requested a signature on the renewal today and a copy. Me said
                signing was impossible and committed to sending the unsigned draft by
                noon tomorrow. Ira committed to finding an authorized signer this
                afternoon.
                """.replacingOccurrences(of: "\n", with: " "),
            refs: ["audio@13:02", "audio@13:03", "audio@13:04"]
        ),
        .init(
            day: "2026-12-05",
            text: """
                Me committed to posting a bridge reopening notice at four today only
                if the inspector clears the bridge by three. Otherwise, Me will post a
                delay notice at four. Sol reported that the inspection was still
                pending.
                """.replacingOccurrences(of: "\n", with: " "),
            refs: ["audio@08:31", "audio@08:32", "audio@08:33", "audio@08:35"]
        ),
        .init(
            day: "2026-12-06",
            text: """
                Screen titles mentioned transfer approval, wiring a balance and
                marking a transfer complete. The evidence contains no speech and
                establishes no commitment, approval or completed transfer.
                """.replacingOccurrences(of: "\n", with: " "),
            refs: ["screen@10:00", "screen@10:05", "screen@10:08"]
        ),
        .init(
            day: "2026-12-07",
            text: """
                Uma reported that the staging check passed and production failed. Me
                reported the decision to hold the rollout and confirmed that nothing
                was deployed. Uma ruled out retrying production tonight.
                """.replacingOccurrences(of: "\n", with: " "),
            refs: ["audio@14:06", "audio@14:07", "audio@14:08"]
        ),
        .init(
            day: "2026-12-08",
            text: """
                Tess of Cedar Press committed to delivering the proof by Thursday. Me
                committed to reviewing it within two days of receipt. Tess said
                printing still requires written approval.
                """.replacingOccurrences(of: "\n", with: " "),
            refs: ["audio@15:01", "audio@15:02", "audio@15:03"]
        ),
        .init(
            day: "2026-12-09",
            text: """
                Dev reported yesterday's agreement on 80 blue badges. Me announced
                today's final decision replacing it with 60 green badges. Dev
                confirmed the change and reported having already canceled the old
                order. Me committed to ordering the new batch on December 12.
                """.replacingOccurrences(of: "\n", with: " "),
            refs: ["audio@09:01", "audio@09:02", "audio@09:03", "audio@09:04"]
        ),
        .init(
            day: "2026-12-10",
            text: """
                Kai requested a bus reservation for the museum tour. Me needed the
                headcount first and had not agreed to book the bus. Kai committed to
                sending the headcount tomorrow morning. Me confirmed the tour date was
                still undecided.
                """.replacingOccurrences(of: "\n", with: " "),
            refs: ["audio@10:01", "audio@10:02", "audio@16:01", "audio@16:02"]
        ),
        .init(
            day: "2026-12-11",
            text: """
                Sam prioritized stall layout and hall booking. Me offered a layout
                draft by Monday once the budget is settled. Sam said the hall wants a
                200 deposit by the 20th. Me committed to asking the treasurer to pay
                this week. Sam requested a map quote follow-up. Me promised to email
                the printer this afternoon. Priya traced the invoice bug to tax-line
                rounding. Me saw it in morning tests and promised a fix tomorrow.
                Priya suggested shipping version 1.3 on Wednesday after the fix.
                """.replacingOccurrences(of: "\n", with: " "),
            refs: [
                "audio@10:02", "audio@10:04", "audio@10:09", "audio@10:12", "audio@10:20",
                "audio@10:21", "audio@15:01", "audio@15:04", "audio@15:08",
            ]
        ),
    ]
}

struct AgentSummaryCase: Sendable {
    let day: String
    let text: String
    let refs: [String]

    static func validated() throws -> [Self] {
        let rows = GeneratedAgentSummaries.rows
        let days = MCPRecapDay.cases
        guard days.count == 10, rows.count == days.count,
            Set(rows.map(\.day)) == Set(days.map(\.day))
        else { throw SummaryError.incompleteBatch }
        return try days.map { fixture in
            guard let row = rows.first(where: { $0.day == fixture.day }) else {
                throw SummaryError.incompleteBatch
            }
            try row.validate(against: fixture)
            return row
        }
    }

    var manifest: String {
        ([day] + refs.sorted()).joined(separator: " ")
    }

    fileprivate func validate(against fixture: MCPRecapDay) throws {
        let audio = fixture.speech.map { String(format: "audio@%02d:%02d", $0.hour, $0.minute) }
        let screen = fixture.windows.map { String(format: "screen@%02d:%02d", $0.hour, $0.minute) }
        let allowed = Set(audio + screen)
        guard day == fixture.day, !refs.isEmpty, refs.count <= allowed.count,
            allowed.count == audio.count + screen.count, Set(refs).count == refs.count,
            Set(refs).isSubset(of: allowed), manifest.utf8.count <= 512,
            text.utf8.count <= 512, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw SummaryError.invalidRow }
    }
}

private enum SummaryError: Error {
    case incompleteBatch, invalidRow
}

@Test func agentSummaryRejectsUnboundEvidenceAndOversizedText() throws {
    let day = try #require(MCPRecapDay.cases.first)
    let marker = String(repeating: "é", count: 256)
    let ref = "audio@10:02"
    try AgentSummaryCase(day: day.day, text: marker, refs: [ref]).validate(against: day)
    let invalid: [AgentSummaryCase] = [
        .init(day: day.day, text: marker + "a", refs: [ref]),
        .init(day: day.day, text: " ", refs: [ref]),
        .init(day: day.day, text: marker, refs: []),
        .init(day: day.day, text: marker, refs: [ref, ref]),
        .init(day: day.day, text: marker, refs: ["screen@10:02"]),
        .init(day: day.day, text: marker, refs: ["audio@09:07"]),
        .init(day: "2026-12-02", text: marker, refs: [ref]),
    ]
    for row in invalid {
        #expect(throws: SummaryError.invalidRow) { try row.validate(against: day) }
    }
}
