import Foundation
import RecallStorage

public enum PinFormatter {
    public static func text(_ pins: [Pin], timeZone: TimeZone = .current) -> String {
        guard !pins.isEmpty else { return "No pins yet." }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = SinceParser.displayFormat
        return pins.map { pin in
            let fields = [pin.app, pin.title, pin.url ?? "", pin.note ?? ""]
            let shown = fields.filter { !$0.isEmpty }.map(TerminalText.clean)
            return ([formatter.string(from: pin.time)] + shown).joined(separator: "  ")
        }
        .joined(separator: "\n")
    }
}
