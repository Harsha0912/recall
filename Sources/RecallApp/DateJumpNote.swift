import RecallKit
import SwiftUI

struct DateJumpNote: View {
    static let title = "Is this Mac’s date right?"
    static let confirm = "Date Is Right, Delete Old Recordings"
    static let confirmWhileHeld = "Date Is Right"
    static let keep = "Keep Everything for Now"

    let jump: DateJump
    let isKept: Bool
    var isHeld = false
    let measure: (@Sendable () async throws -> OldRecordings)?
    let handle: (MenuAction) -> Void
    @State private var old: OldRecordings?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(Self.title).fontWeight(.semibold)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Text(Self.reason(jump, today: Date()))
                Text(Self.choice(old, isHeld: isHeld))
                Text(Self.wrong)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(isHeld ? Self.confirmWhileHeld : Self.confirm) {
                    handle(.confirmDate(jump))
                }
                if !isKept {
                    Button(Self.keep) { handle(.keepOldRecordings(jump)) }
                }
            }
        }
        .task(id: jump, priority: .utility) {
            let found = try? await measure?()
            guard !Task.isCancelled else { return }
            old = found
        }
    }

    static func reason(
        _ jump: DateJump,
        today: Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let style = Date.FormatStyle(
            date: .long,
            time: .omitted,
            locale: locale,
            calendar: calendar,
            timeZone: calendar.timeZone
        )
        return "It says \(today.formatted(style)). That’s \(jump.days) days later than Recall "
            + "expected, so Recall has stopped deleting old recordings. That’s normal if this "
            + "Mac was switched off for that long."
    }

    static func choice(
        _ old: OldRecordings?,
        isHeld: Bool = false,
        locale: Locale = .current
    ) -> String {
        guard !isHeld else {
            return "If the date is right, Recall still deletes nothing until you turn off "
                + "keeping old video and audio on Google Drive."
        }
        guard let old else {
            return "If the date is right, Recall can clean up what’s past your limits."
        }
        let sentence = old.sentence(movesToDrive: false, locale: locale)
        return "If the date is right, \(sentence)."
    }

    static let wrong =
        "If it’s wrong, correct it in System Settings. Recall then carries on by itself."
}
